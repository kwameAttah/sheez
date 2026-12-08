import { Router } from 'express';
import { z } from 'zod';
import { customerGroupService } from '../services/customer-group.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createGroupSchema = z.object({
  name: z.string().min(1).max(100),
  color: z.string().optional(),
  description: z.string().optional(),
});

const updateGroupSchema = z.object({
  name: z.string().min(1).max(100).optional(),
  color: z.string().optional(),
  description: z.string().optional(),
  isActive: z.boolean().optional(),
});

// GET /api/customer-groups
router.get(
  '/',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (_req, res) => {
    const groups = await customerGroupService.list();
    res.json({ success: true, data: groups });
  })
);

// POST /api/customer-groups
router.post(
  '/',
  authenticate,
  requirePermission('customers.manage_groups'),
  asyncHandler(async (req, res) => {
    const input = createGroupSchema.parse(req.body);
    const group = await customerGroupService.create(input);
    res.status(201).json({ success: true, data: group });
  })
);

// PUT /api/customer-groups/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('customers.manage_groups'),
  asyncHandler(async (req, res) => {
    const input = updateGroupSchema.parse(req.body);
    const group = await customerGroupService.update(req.params.id, input);
    res.json({ success: true, data: group });
  })
);

// POST /api/customer-groups/:id/members — bulk-add existing customers to a group
const addMembersSchema = z.object({
  customerIds: z.array(z.string()).min(1).max(1000),
});

router.post(
  '/:id/members',
  authenticate,
  requirePermission('customers.manage_groups'),
  asyncHandler(async (req, res) => {
    const { customerIds } = addMembersSchema.parse(req.body);
    const result = await customerGroupService.addMembers(req.params.id, customerIds);
    res.json({ success: true, data: result });
  })
);

// DELETE /api/customer-groups/:id/members/:customerId — take one customer out
// of the group. Only the label goes: the customer itself is untouched (deleting
// the customer everywhere is `DELETE /api/customers/:customerId`, which needs
// `customers.delete`).
router.delete(
  '/:id/members/:customerId',
  authenticate,
  requirePermission('customers.manage_groups'),
  asyncHandler(async (req, res) => {
    const result = await customerGroupService.removeMembers(req.params.id as string, [
      req.params.customerId as string,
    ]);
    res.json({ success: true, data: result });
  })
);

// DELETE /api/customer-groups/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('customers.manage_groups'),
  asyncHandler(async (req, res) => {
    await customerGroupService.delete(req.params.id);
    res.json({ success: true, message: 'Group deleted' });
  })
);

export default router;
