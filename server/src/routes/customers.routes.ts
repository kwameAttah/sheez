import { Router, Request, Response, NextFunction } from 'express';
import { z } from 'zod';
import multer from 'multer';
import * as XLSX from 'xlsx';
import { customerService } from '../services/customer.service.js';
import { customerTierService } from '../services/customer-tier.service.js';
import { ocrService } from '../services/ocr.service.js';
import { chargeService } from '../services/charge.service.js';
import { platformConfigService } from '../services/super-admin/platform-config.service.js';
import { auditService } from '../services/audit.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { requireAdmin } from '../middleware/roleGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { tenantStorage } from '../lib/tenant-context.js';

const router = Router();

// Multer for bulk upload (memory storage, 5MB limit)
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

// Flexible column header mapping
function mapColumnHeaders(raw: Record<string, any>): Record<string, string | undefined> {
  const result: Record<string, string | undefined> = {};
  for (const [key, value] of Object.entries(raw)) {
    const k = key.toLowerCase().replace(/[_\s]+/g, '');
    const val = value != null ? String(value).trim() : undefined;

    if (['name', 'customername', 'fullname', 'customer'].includes(k)) {
      result.name = val;
    } else if (['phone', 'phonenumber', 'mobile', 'mobilenumber', 'tel', 'telephone'].includes(k)) {
      result.phone = val;
    } else if (['email', 'emailaddress', 'mail'].includes(k)) {
      result.email = val;
    } else if (['address', 'defaultaddress', 'customeraddress'].includes(k)) {
      result.defaultAddress = val;
    } else if (['landmark', 'nearestlandmark'].includes(k)) {
      result.landmark = val;
    } else if (['notes', 'note', 'comment', 'comments'].includes(k)) {
      result.notes = val;
    } else if (['workplace', 'company', 'work', 'employer'].includes(k)) {
      result.workplace = val;
    }
  }
  return result;
}

// POST /api/customers/bulk-upload
router.post(
  '/bulk-upload',
  authenticate,
  requirePermission('customers.create'),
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
      row: index + 2, // +2: row 1 is header, data starts at row 2
      ...mapColumnHeaders(raw),
    }));

    const groupId = typeof req.body?.groupId === 'string' ? req.body.groupId : undefined;
    const result = await customerService.bulkCreate(rows, {
      groupIds: groupId ? [groupId] : undefined,
    });
    res.json({ success: true, data: result });
  })
);

// ==================== Bulk import (template / preview / OCR / commit) ====================

// Multer for OCR images (memory storage, 8MB each, up to 10 files)
const imageUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 8 * 1024 * 1024, files: 10 },
  fileFilter: (_req, file, cb) => {
    if (/^image\/(png|jpe?g|webp)$/i.test(file.mimetype)) {
      cb(null, true);
    } else {
      cb(new Error('Unsupported image type. Allowed: PNG, JPEG, WEBP'));
    }
  },
});

// GET /api/customers/import/template — download a blank xlsx (Name, Phone)
router.get(
  '/import/template',
  authenticate,
  requirePermission('customers.create'),
  asyncHandler(async (_req, res) => {
    const ws = XLSX.utils.json_to_sheet([{ Name: 'John Doe', Phone: '+233200000000' }]);
    ws['!cols'] = [{ wch: 28 }, { wch: 20 }];
    const wb = XLSX.utils.book_new();
    XLSX.utils.book_append_sheet(wb, ws, 'Customers');
    const buf = XLSX.write(wb, { type: 'buffer', bookType: 'xlsx' });
    res.setHeader(
      'Content-Type',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
    );
    res.setHeader('Content-Disposition', 'attachment; filename="customer-import-template.xlsx"');
    res.send(buf);
  })
);

// POST /api/customers/import/parse-excel — parse a sheet into rows WITHOUT creating
router.post(
  '/import/parse-excel',
  authenticate,
  requirePermission('customers.create'),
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

    const rows = rawRows.map((raw, index) => {
      const mapped = mapColumnHeaders(raw);
      return {
        row: index + 2, // +2: row 1 is header, data starts at row 2
        name: mapped.name ?? '',
        phone: mapped.phone ?? '',
      };
    });

    res.json({ success: true, data: { rows } });
  })
);

// POST /api/customers/import/ocr — extract name/phone pairs from images via the AI provider
router.post(
  '/import/ocr',
  authenticate,
  requirePermission('customers.create'),
  imageUpload.array('images', 10),
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    const files = (req.files as Express.Multer.File[] | undefined) ?? [];
    if (files.length === 0) {
      return res.status(400).json({ success: false, message: 'No images provided' });
    }
    const cfg = await platformConfigService.getAiProviderConfigRaw();
    // Meter one AI action per image at the sell price (per-tenant override →
    // platform). AI is NON-BLOCKING: an unfunded/short wallet still extracts,
    // it just isn't charged; a provider failure refunds what was charged.
    const charge = await chargeService.charge({
      channel: 'AI',
      quantity: files.length,
      description: `AI customer import (${files.length} image${files.length === 1 ? '' : 's'})`,
      userId: req.user!.id,
    });
    try {
      const images = files.map((f) => ({ buffer: f.buffer, mimeType: f.mimetype }));
      const extracted = await ocrService.extractCustomers(images, cfg);
      const rows = extracted.map((r, index) => ({ row: index + 1, name: r.name, phone: r.phone }));
      res.json({ success: true, data: { rows } });
    } catch (err) {
      if (charge.charged) {
        await chargeService.refundCharge({
          channel: 'AI',
          amountCents: charge.amountCents,
          description: 'Refund - AI customer import failed',
          userId: req.user!.id,
          walletKey: charge.walletKey,
        });
      }
      throw err;
    }
  })
);

// POST /api/customers/import/commit — create customers from confirmed rows
const importCommitSchema = z.object({
  rows: z
    .array(
      z.object({
        name: z.string().min(1),
        phone: z.string().min(1),
      })
    )
    .min(1),
  // Optional: assign every imported customer to this group (selectable later as
  // an SMS audience).
  groupId: z.string().optional(),
});

router.post(
  '/import/commit',
  authenticate,
  requirePermission('customers.create'),
  asyncHandler(async (req, res) => {
    const input = importCommitSchema.parse(req.body);
    const rows = input.rows.map((r, index) => ({ row: index + 1, name: r.name, phone: r.phone }));
    const result = await customerService.bulkCreate(rows, {
      groupIds: input.groupId ? [input.groupId] : undefined,
    });
    res.json({ success: true, data: result });
  })
);

const createCustomerSchema = z.object({
  name: z.string().min(1),
  phone: z.string().min(1),
  email: z.string().email().optional(),
  defaultAddress: z.string().optional(),
  landmark: z.string().optional(),
  notes: z.string().optional(),
  dateOfBirth: z.string().optional(),
  workplace: z.string().optional(),
  gender: z.enum(['MALE', 'FEMALE']).optional(),
  tierId: z.string().optional(),
  groupIds: z.array(z.string()).optional(),
});

const updateCustomerSchema = z.object({
  name: z.string().min(1).optional(),
  phone: z.string().min(1).optional(),
  email: z.string().email().optional().nullable(),
  defaultAddress: z.string().optional().nullable(),
  landmark: z.string().optional().nullable(),
  notes: z.string().optional().nullable(),
  dateOfBirth: z.string().optional().nullable(),
  workplace: z.string().optional().nullable(),
  gender: z.enum(['MALE', 'FEMALE']).optional().nullable(),
  tierId: z.string().optional(),
  groupIds: z.array(z.string()).optional(),
});

const createAddressSchema = z.object({
  label: z.string().optional(),
  address: z.string().min(1),
  landmark: z.string().optional(),
  deliveryZoneId: z.string().optional(),
  isDefault: z.boolean().optional(),
});

const setTierSchema = z.object({
  tierId: z.string().min(1),
});

// GET /api/customers
router.get(
  '/',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const { search, page, limit, tierId, activity, period, groupId } = req.query;
    const result = await customerService.list({
      search: search as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      tierId: tierId as string,
      activity: activity as 'active' | 'inactive' | undefined,
      period: period as 'all' | 'today' | 'week' | 'month' | undefined,
      groupId: groupId as string | undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/customers/stats - Total / male / female counts for a period.
// MUST be registered before `GET /:id` so ":id" doesn't capture "stats".
router.get(
  '/stats',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const stats = await customerService.getStats(req.query.period as string | undefined);
    res.json({ success: true, data: stats });
  })
);

// GET /api/customers/search
router.get(
  '/search',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const { q } = req.query;
    if (!q) {
      return res.json({ success: true, data: [] });
    }
    const customers = await customerService.searchByPhone(q as string);
    res.json({ success: true, data: customers });
  })
);

// ==================== Trash (soft delete) ====================
// Every `/deleted*` route MUST be registered before `GET|DELETE /:id`, or ":id"
// captures "deleted".

const bulkDeleteSchema = z.object({
  ids: z.array(z.string().min(1)).min(1).max(200),
});

// GET /api/customers/deleted - Soft-deleted customers, newest first
router.get(
  '/deleted',
  authenticate,
  requirePermission('customers.delete'),
  asyncHandler(async (req, res) => {
    const { page, limit, search } = req.query;
    const result = await customerService.listDeleted({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      search: search as string | undefined,
    });
    res.json({ success: true, ...result });
  })
);

// POST /api/customers/deleted/:id/restore - Undo a soft delete
router.post(
  '/deleted/:id/restore',
  authenticate,
  requirePermission('customers.delete'),
  asyncHandler(async (req, res) => {
    const customer = await customerService.restore(req.params.id);
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: 'RESTORE',
      category: 'CUSTOMERS',
      entityType: 'CUSTOMER',
      entityId: req.params.id,
      details: { name: customer.name, phone: customer.phone },
    });
    res.json({ success: true, data: customer });
  })
);

// DELETE /api/customers/deleted - Empty the trash (permanent, ADMIN only)
router.delete(
  '/deleted',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    const result = await customerService.emptyTrash();
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: 'PURGE',
      category: 'CUSTOMERS',
      entityType: 'CUSTOMER',
      details: { purged: result.purged },
    });
    res.json({ success: true, data: result });
  })
);

// DELETE /api/customers/deleted/:id - Permanently drop one trashed customer (ADMIN only)
router.delete(
  '/deleted/:id',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    const result = await customerService.purgeDeleted(req.params.id);
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: 'PURGE',
      category: 'CUSTOMERS',
      entityType: 'CUSTOMER',
      entityId: req.params.id,
    });
    res.json({ success: true, data: result });
  })
);

// POST /api/customers/bulk-delete - Soft-delete the multi-selected customers
router.post(
  '/bulk-delete',
  authenticate,
  requirePermission('customers.delete'),
  asyncHandler(async (req, res) => {
    const { ids } = bulkDeleteSchema.parse(req.body);
    const result = await customerService.softDeleteMany(ids, {
      id: req.user!.id,
      name: req.user!.name,
    });
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: 'DELETE',
      category: 'CUSTOMERS',
      entityType: 'CUSTOMER',
      details: { requested: ids.length, deleted: result.deleted, failed: result.failed.length },
    });
    res.json({ success: true, data: result });
  })
);

// GET /api/customers/lookup/:phone - Quick lookup for POS (returns null instead of 404)
router.get(
  '/lookup/:phone',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const customer = await customerService.lookupByPhone(req.params.phone);
    res.json({ success: true, data: customer });
  })
);

// GET /api/customers/:id/profile - Enriched profile
router.get(
  '/:id/profile',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const profile = await customerService.getProfile(req.params.id);
    res.json({ success: true, data: profile });
  })
);

// GET /api/customers/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const customer = await customerService.getById(req.params.id);
    res.json({ success: true, data: customer });
  })
);

// GET /api/customers/:id/orders
router.get(
  '/:id/orders',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const { page, limit } = req.query;
    const result = await customerService.getOrderHistory(req.params.id, {
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// POST /api/customers
router.post(
  '/',
  authenticate,
  requirePermission('customers.create'),
  asyncHandler(async (req, res) => {
    const input = createCustomerSchema.parse(req.body);
    const customer = await customerService.create(input);
    res.status(201).json({ success: true, data: customer });
  })
);

// PUT /api/customers/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    const input = updateCustomerSchema.parse(req.body);
    const customer = await customerService.update(req.params.id, input);
    res.json({ success: true, data: customer });
  })
);

// DELETE /api/customers/:id - Soft delete (moves to the trash; restorable)
router.delete(
  '/:id',
  authenticate,
  requirePermission('customers.delete'),
  asyncHandler(async (req, res) => {
    const result = await customerService.softDelete(req.params.id, {
      id: req.user!.id,
      name: req.user!.name,
    });
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: 'DELETE',
      category: 'CUSTOMERS',
      entityType: 'CUSTOMER',
      entityId: req.params.id,
      details: { name: result.name },
    });
    res.json({ success: true, message: 'Customer moved to trash', data: result });
  })
);

// POST /api/customers/:id/tier - Set manual tier
router.post(
  '/:id/tier',
  authenticate,
  requirePermission('customers.manage_tiers'),
  asyncHandler(async (req, res) => {
    const { tierId } = setTierSchema.parse(req.body);
    const customer = await customerTierService.setManualTier(req.params.id, tierId);
    res.json({ success: true, data: customer });
  })
);

// DELETE /api/customers/:id/tier-override - Clear manual override
router.delete(
  '/:id/tier-override',
  authenticate,
  requirePermission('customers.manage_tiers'),
  asyncHandler(async (req, res) => {
    const customer = await customerTierService.clearManualOverride(req.params.id);
    res.json({ success: true, data: customer });
  })
);

// POST /api/customers/:id/sms-opt-out - Mark customer as opted out of SMS marketing
router.post(
  '/:id/sms-opt-out',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    const customer = await customerService.setSmsConsent(req.params.id, false);
    res.json({ success: true, data: customer });
  })
);

// POST /api/customers/:id/sms-opt-in - Re-subscribe customer to SMS marketing
router.post(
  '/:id/sms-opt-in',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    const customer = await customerService.setSmsConsent(req.params.id, true);
    res.json({ success: true, data: customer });
  })
);

// POST /api/customers/:id/addresses
router.post(
  '/:id/addresses',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    const input = createAddressSchema.parse(req.body);
    const address = await customerService.addAddress({ ...input, customerId: req.params.id });
    res.status(201).json({ success: true, data: address });
  })
);

// DELETE /api/customers/:customerId/addresses/:addressId
router.delete(
  '/:customerId/addresses/:addressId',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    await customerService.deleteAddress(req.params.addressId);
    res.json({ success: true, message: 'Address deleted' });
  })
);

export default router;
