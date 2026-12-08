import { Router, Request, Response, NextFunction } from 'express';
import { z } from 'zod';
import multer from 'multer';
import * as XLSX from 'xlsx';
import { giftPackageService } from '../services/gift-package.service.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { featureGuard } from '../middleware/featureGuard.js';
import { tenantStorage } from '../lib/tenant-context.js';
import { productService } from '../services/product.service.js';

const router = Router();

// Whole admin module is entitlement-gated: 403 when the tenant's
// `gift_packages` feature is toggled off (System Console / super-admin).
// Customer-facing gift flows live in public.routes.ts with their own check.
router.use(featureGuard('gift_packages'));

// Multer for bulk import (memory storage, 5MB limit)
const bulkUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 5 * 1024 * 1024 },
  fileFilter: (_req, file, cb) => {
    const allowed = [
      'text/csv',
      'application/vnd.ms-excel',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'application/csv',
    ];
    if (allowed.includes(file.mimetype) || file.originalname.match(/\.(csv|xlsx|xls)$/i)) {
      cb(null, true);
    } else {
      cb(new Error('Unsupported file type. Allowed: CSV, XLSX, XLS'));
    }
  },
});

// Re-establish AsyncLocalStorage tenant context after multer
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

const itemSchema = z.object({
  productId: z.string().min(1),
  quantity: z.number().int().min(1).default(1),
  isOptional: z.boolean().default(false),
  isDefault: z.boolean().default(true),
});

const createSchema = z.object({
  name: z.string().min(1, 'Name is required'),
  description: z.string().optional(),
  price: z.number().positive('Price must be positive'),
  compareAtPrice: z.number().positive().optional(),
  image: z.string().optional(),
  occasions: z.array(z.string()).optional(),
  allowCustomization: z.boolean().optional(),
  sortOrder: z.number().int().optional(),
  items: z.array(itemSchema).min(1, 'At least one item is required'),
});

const updateSchema = z.object({
  name: z.string().min(1).optional(),
  description: z.string().optional().nullable(),
  price: z.number().positive().optional(),
  compareAtPrice: z.number().positive().optional().nullable(),
  image: z.string().optional().nullable(),
  occasions: z.array(z.string()).optional(),
  allowCustomization: z.boolean().optional(),
  sortOrder: z.number().int().optional(),
  isActive: z.boolean().optional(),
  items: z.array(itemSchema).optional(),
});

// POST /api/gift-packages/import-headers — extract column headers from uploaded file
router.post(
  '/import-headers',
  requirePermission('gifts.create'),
  bulkUpload.single('file'),
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) {
      return res.status(400).json({ success: false, message: 'No file uploaded' });
    }

    const workbook = XLSX.read(req.file.buffer, { type: 'buffer' });
    const sheetName = workbook.SheetNames[0];
    if (!sheetName) {
      return res.status(400).json({ success: false, message: 'No sheets found in file' });
    }

    const sheet = workbook.Sheets[sheetName];
    const rows = XLSX.utils.sheet_to_json<Record<string, any>>(sheet, { defval: '' });
    if (rows.length === 0) {
      return res.status(400).json({ success: false, message: 'No data rows found' });
    }

    const headers = Object.keys(rows[0]);
    res.json({ success: true, data: { headers, rowCount: rows.length } });
  })
);

// POST /api/gift-packages/import — bulk import gift packages with column mapping
router.post(
  '/import',
  requirePermission('gifts.create'),
  bulkUpload.single('file'),
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) {
      return res.status(400).json({ success: false, message: 'No file uploaded' });
    }

    let mapping: Record<string, string>;
    try {
      mapping = JSON.parse(req.body.mapping || '{}');
    } catch {
      return res.status(400).json({ success: false, message: 'Invalid mapping JSON' });
    }

    const workbook = XLSX.read(req.file.buffer, { type: 'buffer' });
    const sheetName = workbook.SheetNames[0];
    if (!sheetName) {
      return res.status(400).json({ success: false, message: 'No sheets found in file' });
    }

    const sheet = workbook.Sheets[sheetName];
    const rawRows = XLSX.utils.sheet_to_json<Record<string, any>>(sheet, { defval: '' });

    // Apply column mapping: mapping is { fileHeader: fieldName }
    const mappedRows = rawRows.map((raw) => {
      const mapped: Record<string, string> = {};
      for (const [fileHeader, fieldName] of Object.entries(mapping)) {
        if (fieldName && fieldName !== 'skip' && raw[fileHeader] !== undefined) {
          mapped[fieldName] = String(raw[fileHeader]);
        }
      }
      return mapped;
    });

    const result = await giftPackageService.bulkImport(mappedRows);
    res.json({ success: true, data: result });
  })
);

// GET /api/gift-packages/products — product search for gift package builder
router.get(
  '/products',
  requirePermission('gifts.view'),
  asyncHandler(async (req, res) => {
    const search = req.query.search as string | undefined;
    const limit = parseInt(req.query.limit as string) || 200;

    // Products are on Firestore — reuse productService (prefix search on
    // name/sku/barcode). Returns the subset the gift builder needs.
    const result = await productService.list({ search, isActive: true, limit });
    const products = result.data.map((p) => ({
      id: p.id,
      name: p.name,
      image: p.image ?? null,
      sellingPrice: p.sellingPrice,
      giftOnly: p.giftOnly,
    }));

    res.json({ success: true, data: products });
  })
);

// GET /api/gift-packages
router.get(
  '/',
  requirePermission('gifts.view'),
  asyncHandler(async (req, res) => {
    const page = parseInt(req.query.page as string) || 1;
    const limit = parseInt(req.query.limit as string) || 50;
    const isActive = req.query.isActive !== undefined
      ? req.query.isActive === 'true'
      : undefined;
    const search = req.query.search as string | undefined;

    const result = await giftPackageService.list({ page, limit, isActive, search });
    res.json({ success: true, ...result });
  })
);

// GET /api/gift-packages/:id
router.get(
  '/:id',
  requirePermission('gifts.view'),
  asyncHandler(async (req, res) => {
    const pkg = await giftPackageService.getById(req.params.id);
    res.json({ success: true, data: pkg });
  })
);

// POST /api/gift-packages
router.post(
  '/',
  requirePermission('gifts.create'),
  asyncHandler(async (req, res) => {
    const input = createSchema.parse(req.body);
    const pkg = await giftPackageService.create(input);
    res.status(201).json({ success: true, data: pkg });
  })
);

// PUT /api/gift-packages/:id
router.put(
  '/:id',
  requirePermission('gifts.edit'),
  asyncHandler(async (req, res) => {
    const input = updateSchema.parse(req.body);
    const pkg = await giftPackageService.update(req.params.id, input);
    res.json({ success: true, data: pkg });
  })
);

// DELETE /api/gift-packages/:id
router.delete(
  '/:id',
  requirePermission('gifts.delete'),
  asyncHandler(async (req, res) => {
    await giftPackageService.delete(req.params.id);
    res.json({ success: true, message: 'Gift package deleted' });
  })
);

export default router;
