import { Router } from 'express';
import { z } from 'zod';
import {
  DEVICE_TYPES,
  deviceManagementService,
} from '../../services/super-admin/device-management.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

// The retired hirobase portal's device routes. The live surface is the in-app
// System console (/api/system/… in system.routes.ts); both call the same
// service, so the assignment fields the console writes are never clobbered
// here — an omitted field is left untouched.
const router = Router();

const deviceTypeEnum = z.enum(DEVICE_TYPES);

const createSchema = z.object({
  type: deviceTypeEnum,
  brand: z.string().min(1).max(100),
  color: z.string().max(50).optional().nullable(),
  serialNumber: z.string().max(100).optional().nullable(),
  datePurchased: z.string().optional().nullable(),
  amount: z.number().min(0).optional().nullable(),
  otherSpecs: z.string().max(1000).optional().nullable(),
  image: z.string().optional().nullable(),
  note: z.string().max(1000).optional().nullable(),
});

const updateSchema = createSchema.partial();

// GET /super-admin/devices/tenants/:tenantId
router.get(
  '/tenants/:tenantId',
  asyncHandler(async (req, res) => {
    const data = await deviceManagementService.list(req.params.tenantId);
    res.json({ success: true, data });
  })
);

// POST /super-admin/devices/tenants/:tenantId
router.post(
  '/tenants/:tenantId',
  asyncHandler(async (req, res) => {
    const input = createSchema.parse(req.body);
    const data = await deviceManagementService.create(
      req.params.tenantId,
      input,
      req.superAdmin!.id
    );
    res.status(201).json({ success: true, data });
  })
);

// PATCH /super-admin/devices/:id
router.patch(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateSchema.parse(req.body);
    const data = await deviceManagementService.update(
      req.params.id,
      input,
      req.superAdmin!.id
    );
    res.json({ success: true, data });
  })
);

// DELETE /super-admin/devices/:id
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    await deviceManagementService.delete(req.params.id, req.superAdmin!.id);
    res.json({ success: true });
  })
);

export default router;
