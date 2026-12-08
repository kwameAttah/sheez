import { Router, type NextFunction, type Request, type Response } from 'express';
import multer from 'multer';
import { z } from 'zod';
import { AppError, asyncHandler } from '../middleware/errorHandler.js';
import { AuditCategory } from '../constants/enums.js';
import { logSystemEventFromReq } from '../lib/system-audit.js';
import { imageLibraryService } from '../services/image-library.service.js';
import { mediaQuotaService } from '../services/media-quota.service.js';

/**
 * Platform image library + product-photo assignment — the console's manual
 * counterpart to the BYA agent's image pipeline. Mounted from system.routes.ts
 * AFTER its requireRole(SYSTEM_ADMIN), so everything here is platform-staff
 * only. Assignment copies the object into the target store (see
 * image-library.service.ts for why referencing would be a trap).
 */

const router = Router();

// Same images-only gate as device evidence: reject at the boundary with a
// clean 400, never an opaque multer 500.
const LIBRARY_IMAGE_MIME = [
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/gif',
  'image/heic',
  'image/heif',
];

const libraryUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (LIBRARY_IMAGE_MIME.includes(file.mimetype.toLowerCase())) cb(null, true);
    else cb(new Error('Images only — JPEG, PNG, WebP, GIF or HEIC'));
  },
});

function libraryUploadErrors(err: unknown, _req: Request, _res: Response, next: NextFunction) {
  if (err instanceof multer.MulterError && err.code === 'LIMIT_FILE_SIZE') {
    next(new AppError(400, 'That image is larger than 10MB'));
  } else if (err instanceof Error) {
    next(new AppError(400, err.message));
  } else {
    next(err);
  }
}

// GET /api/system/image-library-config — the include-tenant-uploads switch.
router.get(
  '/image-library-config',
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await imageLibraryService.getConfig() });
  }),
);

const libraryConfigSchema = z.object({ includeTenantUploads: z.boolean() });

// PUT /api/system/image-library-config
router.put(
  '/image-library-config',
  asyncHandler(async (req, res) => {
    const input = libraryConfigSchema.parse(req.body) as { includeTenantUploads: boolean };
    const data = await imageLibraryService.updateConfig(input);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'IMAGE_LIBRARY_CONFIG',
      newValue: data,
    });
    res.json({ success: true, data });
  }),
);

// GET /api/system/image-library?search=&limit=
router.get(
  '/image-library',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const images = await imageLibraryService.list({
      search: typeof q.search === 'string' && q.search ? q.search : undefined,
      limit: q.limit ? Number(q.limit) : undefined,
    });
    res.json({ success: true, data: { images } });
  }),
);

// POST /api/system/image-library — multipart field "file" (+ optional alt)
router.post(
  '/image-library',
  libraryUpload.single('file'),
  libraryUploadErrors,
  asyncHandler(async (req, res) => {
    if (!req.file) throw new AppError(400, 'An image file is required (field "file")');
    const alt =
      typeof req.body?.alt === 'string' && req.body.alt.trim()
        ? req.body.alt.trim().slice(0, 200)
        : null;
    const jwt = req.jwtPayload!;
    const image = await imageLibraryService.upload(req.file, alt, {
      uid: jwt.userId,
      email: jwt.email,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'IMAGE_LIBRARY_UPLOAD',
      newValue: { id: image.id, name: image.name },
    });
    res.status(201).json({ success: true, data: image });
  }),
);

const idSchema = z.object({ id: z.string().min(1).max(64) });

// DELETE /api/system/image-library/:id — platform uploads only.
router.delete(
  '/image-library/:id',
  asyncHandler(async (req, res) => {
    const { id } = idSchema.parse(req.params);
    await imageLibraryService.remove(id);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'IMAGE_LIBRARY_DELETE',
      newValue: { id },
    });
    res.json({ success: true });
  }),
);

// ---------------------------------------------------------------------------
// Per-store media quota (how many images / how much storage a store may hold).
// Limits live on tenants/{id}.mediaQuota; usage is computed live.
// ---------------------------------------------------------------------------

// GET /api/system/tenants/:id/media-quota — limits + live usage.
router.get(
  '/tenants/:id/media-quota',
  asyncHandler(async (req, res) => {
    const { id } = idSchema.parse(req.params);
    res.json({ success: true, data: await mediaQuotaService.getStatus(id) });
  }),
);

const quotaSchema = z
  .object({
    maxImages: z.number().int().min(0).max(1_000_000).optional(),
    maxBytes: z.number().int().min(0).max(5 * 1024 ** 4).optional(),
  })
  .refine((v) => v.maxImages !== undefined || v.maxBytes !== undefined, {
    message: 'Nothing to update',
  });

// PUT /api/system/tenants/:id/media-quota — raise (or lower) the limits.
router.put(
  '/tenants/:id/media-quota',
  asyncHandler(async (req, res) => {
    const { id } = idSchema.parse(req.params);
    const input = quotaSchema.parse(req.body) as { maxImages?: number; maxBytes?: number };
    const data = await mediaQuotaService.setQuota(id, input);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'MEDIA_QUOTA_SET',
      tenantId: id,
      newValue: { maxImages: data.maxImages, maxBytes: data.maxBytes },
    });
    res.json({ success: true, data });
  }),
);

const assignParamsSchema = z.object({
  id: z.string().min(1).max(64),
  productId: z.string().min(1).max(128),
});

const assignSchema = z.object({
  source: z.enum(['PLATFORM', 'TENANT']),
  mediaId: z.string().min(1).max(128),
  tenantId: z.string().min(1).max(64).optional(),
});

// POST /api/system/tenants/:id/products/:productId/image — copy + assign.
router.post(
  '/tenants/:id/products/:productId/image',
  asyncHandler(async (req, res) => {
    const params = assignParamsSchema.parse(req.params);
    // Cast: this repo's zod/TS pairing infers parsed fields as optional (same
    // pattern as system.routes.ts updateSubscriptionSchema); the schema
    // guarantees the shape.
    const input = assignSchema.parse(req.body) as {
      source: 'PLATFORM' | 'TENANT';
      mediaId: string;
      tenantId?: string;
    };
    const result = await imageLibraryService.assignProductImage(
      params.id,
      params.productId,
      input,
      { uid: req.jwtPayload!.userId },
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'PRODUCT_IMAGE_ASSIGN',
      tenantId: params.id,
      newValue: { productId: params.productId, source: input.source, mediaId: input.mediaId },
    });
    res.json({ success: true, data: result });
  }),
);

export default router;
