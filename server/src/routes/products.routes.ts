import { Router, Request, Response, NextFunction } from 'express';
import { z } from 'zod';
import multer from 'multer';
import * as XLSX from 'xlsx';
import { productService } from '../services/product.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { tenantStorage } from '../lib/tenant-context.js';

const router = Router();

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

// Flexible column header mapping for products
function mapProductColumns(raw: Record<string, any>): Record<string, string | undefined> {
  const result: Record<string, string | undefined> = {};
  for (const [key, value] of Object.entries(raw)) {
    const k = key.toLowerCase().replace(/[_\s]+/g, '');
    const val = value != null ? String(value).trim() : undefined;

    if (['name', 'productname', 'product'].includes(k)) {
      result.name = val;
    } else if (['sku', 'productsku'].includes(k)) {
      result.sku = val;
    } else if (['barcode', 'upc', 'ean'].includes(k)) {
      result.barcode = val;
    } else if (['description', 'desc'].includes(k)) {
      result.description = val;
    } else if (['costprice', 'cost', 'unitcost'].includes(k)) {
      result.costPrice = val;
    } else if (['sellingprice', 'price', 'unitprice', 'saleprice'].includes(k)) {
      result.sellingPrice = val;
    } else if (['quantity', 'stock', 'qty'].includes(k)) {
      result.quantity = val;
    } else if (['minstock', 'minimumstock', 'reorderlevel'].includes(k)) {
      result.minStock = val;
    } else if (['category', 'categoryname'].includes(k)) {
      result.categoryName = val;
    } else if (['giftonly', 'giftpackageonly'].includes(k)) {
      result.giftOnly = val;
    }
  }
  return result;
}

const createProductSchema = z.object({
  name: z.string().min(1),
  sku: z.string().optional(),
  barcode: z.string().optional(),
  description: z.string().optional(),
  costPrice: z.number().min(0).optional(),
  sellingPrice: z.number().min(0),
  quantity: z.number().int().min(0).optional(),
  minStock: z.number().int().min(0).optional(),
  categoryId: z.string().optional(),
  image: z.string().optional(),
  giftOnly: z.boolean().optional(),
  privateOnly: z.boolean().optional(),
  trackStock: z.boolean().optional(),
});

const updateProductSchema = z.object({
  name: z.string().min(1).optional(),
  sku: z.string().optional(),
  barcode: z.string().optional(),
  description: z.string().optional(),
  costPrice: z.number().min(0).optional(),
  sellingPrice: z.number().min(0).optional(),
  quantity: z.number().int().min(0).optional(),
  minStock: z.number().int().min(0).optional(),
  categoryId: z.string().nullable().optional(),
  image: z.string().nullable().optional(),
  isActive: z.boolean().optional(),
  giftOnly: z.boolean().optional(),
  privateOnly: z.boolean().optional(),
  trackStock: z.boolean().optional(),
});

// GET /api/products
router.get(
  '/',
  authenticate,
  requirePermission('products.view'),
  asyncHandler(async (req, res) => {
    const { search, categoryId, isActive, lowStock, privateOnly, page, limit } = req.query;
    const result = await productService.list({
      search: search as string,
      categoryId: categoryId as string,
      isActive: isActive === 'all' ? null : isActive === 'true' ? true : isActive === 'false' ? false : undefined,
      lowStock: lowStock === 'true',
      privateOnly: privateOnly === 'true' ? true : privateOnly === 'false' ? false : undefined,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/products/low-stock
router.get(
  '/low-stock',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (_req, res) => {
    const products = await productService.getLowStock();
    res.json({ success: true, data: products });
  })
);

// GET /api/products/generate-sku
router.get(
  '/generate-sku',
  authenticate,
  requirePermission('products.create'),
  asyncHandler(async (req, res) => {
    const { categoryId } = req.query;
    const sku = await productService.generateSku(categoryId as string);
    res.json({ success: true, data: { sku } });
  })
);

// POST /api/products/bulk-import
router.post(
  '/bulk-import',
  authenticate,
  requirePermission('products.create'),
  bulkUpload.single('file'),
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) {
      return res.status(400).json({ success: false, message: 'No file provided' });
    }

    const workbook = XLSX.read(req.file.buffer);
    const sheetName = workbook.SheetNames[0];
    if (!sheetName) {
      return res.status(400).json({ success: false, message: 'File contains no sheets' });
    }

    const rawRows: Record<string, any>[] = XLSX.utils.sheet_to_json(workbook.Sheets[sheetName]);
    if (rawRows.length === 0) {
      return res.status(400).json({ success: false, message: 'File is empty' });
    }

    const rows = rawRows.map((raw, index) => ({
      row: index + 2,
      ...mapProductColumns(raw),
    }));

    const result = await productService.bulkCreate(rows);
    res.json({ success: true, data: result });
  })
);

// GET /api/products/barcode/:code
router.get(
  '/barcode/:code',
  authenticate,
  requirePermission('products.view'),
  asyncHandler(async (req, res) => {
    const product = await productService.getByBarcode(req.params.code);
    res.json({ success: true, data: product });
  })
);

// GET /api/products/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('products.view'),
  asyncHandler(async (req, res) => {
    const product = await productService.getById(req.params.id);
    res.json({ success: true, data: product });
  })
);

// POST /api/products
router.post(
  '/',
  authenticate,
  requirePermission('products.create'),
  asyncHandler(async (req, res) => {
    const input = createProductSchema.parse(req.body);
    const product = await productService.create(input);
    res.status(201).json({ success: true, data: product });
  })
);

// PUT /api/products/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('products.edit'),
  asyncHandler(async (req, res) => {
    const input = updateProductSchema.parse(req.body);
    const product = await productService.update(req.params.id, input);
    res.json({ success: true, data: product });
  })
);

// DELETE /api/products/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('products.delete'),
  asyncHandler(async (req, res) => {
    const result = await productService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
