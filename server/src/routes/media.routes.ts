import { Router, Request, Response, NextFunction } from 'express';
import multer from 'multer';
import { mediaService } from '../services/media.service.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { tenantStorage } from '../lib/tenant-context.js';

const router = Router();

// Configure multer for memory storage (buffer-based upload to Supabase)
const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024 }, // 10MB
  fileFilter: (_req, file, cb) => {
    const allowed = ['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'application/pdf'];
    if (allowed.includes(file.mimetype)) {
      cb(null, true);
    } else {
      cb(new Error('Unsupported file type. Allowed: JPEG, PNG, WebP, GIF, PDF'));
    }
  },
});

// GET /api/media/folders — List distinct folders
router.get(
  '/folders',
  requirePermission('media.view'),
  asyncHandler(async (_req, res) => {
    const folders = await mediaService.getFolders();
    res.json({ success: true, data: folders });
  })
);

// GET /api/media — List with filters
router.get(
  '/',
  requirePermission('media.view'),
  asyncHandler(async (req, res) => {
    const { folder, search, page, limit } = req.query;
    const result = await mediaService.list({
      folder: folder as string,
      search: search as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/media/usage?ids=a,b,c — where each picture is shown (products,
// logos, banner, menu tiles), so the delete confirm can say what a delete takes
// the picture off. A GET on purpose: auditTrail records every successful POST,
// so a POST lookup would write a fake "MEDIA / CREATE" row per check.
// Registered before /:id, which would otherwise read "usage" as an id.
router.get(
  '/usage',
  requirePermission('media.view'),
  asyncHandler(async (req, res) => {
    const raw = typeof req.query.ids === 'string' ? req.query.ids : '';
    const data = await mediaService.usage(raw.split(','));
    res.json({ success: true, data });
  })
);

// GET /api/media/:id — Get by ID
router.get(
  '/:id',
  requirePermission('media.view'),
  asyncHandler(async (req, res) => {
    const media = await mediaService.getById(req.params.id);
    res.json({ success: true, data: media });
  })
);

// Re-establish AsyncLocalStorage tenant context after multer
// Multer's stream processing breaks context propagation, but req.tenantId/tenantSlug survive
const restoreTenantContext = async (req: Request, _res: Response, next: NextFunction) => {
  try {
    tenantStorage.run(
      { tenantId: req.tenantId!, tenantSlug: req.tenantSlug! },
      () => next()
    );
  } catch (err) {
    next(err);
  }
};

// POST /api/media/upload — Upload a file
router.post(
  '/upload',
  requirePermission('media.upload'),
  upload.single('file'),
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) {
      return res.status(400).json({ success: false, message: 'No file provided' });
    }
    const { folder, alt } = req.body;
    const media = await mediaService.upload(req.file, req.user!.id, { folder, alt });
    res.status(201).json({ success: true, data: media });
  })
);

// DELETE /api/media/:id — Delete
router.delete(
  '/:id',
  requirePermission('media.delete'),
  asyncHandler(async (req, res) => {
    const result = await mediaService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
