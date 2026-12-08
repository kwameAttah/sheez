import { Router } from 'express';
import { z } from 'zod';
import { branchService } from '../services/branch.service.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { requireRole } from '../middleware/roleGuard.js';
import { requireStaffGrant } from '../middleware/staffGrants.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { UserRole } from '../constants/enums.js';

// Reads stay on `branches.view` — the switcher, branch-scoped reports and stock
// transfers need them, and everyone who runs the shop keeps them.
//
// Writes are PLATFORM STAFF ONLY. Branch SETUP is provisioning, not a shop setting:
// turning multi-branch on — above all flipping stock to PER_BRANCH — rewires the POS
// money path (it re-seeds stock and changes every sale's decrement), so no shop-side
// account can trip that switch, its own OWNER included. The matching surface is the
// System console's Branches tab, which is SYSTEM_ADMIN-only and the sole place branch
// setup exists; the guard is deliberately no wider than that one surface.
//
// It must be a ROLE guard, not requirePermission('branches.manage'). hasPermission()
// returns true unconditionally for tenant-side ADMIN, and every OWNER that already
// exists still carries a stale `branches.manage` grant (role grants are seeded
// additive-only and are never revoked — permission.service.ts), so a permission check
// would wave through the very accounts this hides from. A role guard is correct on
// tenants that already exist, with no backfill.
const requireBranchSetup = [
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('branches'),
];

const router = Router();

const createBranchSchema = z.object({
  name: z.string().min(1).max(120),
  code: z.string().min(1).max(12),
  address: z.string().max(500).optional(),
  phone: z.string().max(40).optional(),
  email: z.string().email().optional(),
});

const updateBranchSchema = z.object({
  name: z.string().min(1).max(120).optional(),
  address: z.string().max(500).nullable().optional(),
  phone: z.string().max(40).nullable().optional(),
  email: z.string().email().nullable().optional(),
  logo: z.string().nullable().optional(),
  receiptHeader: z.string().max(500).nullable().optional(),
  receiptFooter: z.string().max(500).nullable().optional(),
  // false = orders taken at this branch skip the Kitchen Display.
  kitchenDisplay: z.boolean().optional(),
  isActive: z.boolean().optional(),
});

const configSchema = z.object({
  multiBranchEnabled: z.boolean().optional(),
  stockMode: z.enum(['SHARED', 'PER_BRANCH']).optional(),
  identityMode: z.enum(['CENTRAL', 'PER_BRANCH']).optional(),
  billingMode: z.enum(['CENTRAL', 'PER_BRANCH']).optional(),
});

// GET /api/branches — list (used by the app-shell switcher + management UI)
router.get(
  '/',
  requirePermission('branches.view'),
  asyncHandler(async (req, res) => {
    const includeInactive = req.query.includeInactive === 'true';
    const data = await branchService.list({ includeInactive });
    res.json({ success: true, data });
  }),
);

// GET /api/branches/config — branching config (multi-branch toggle + modes)
router.get(
  '/config',
  requirePermission('branches.view'),
  asyncHandler(async (_req, res) => {
    const data = await branchService.getConfig();
    res.json({ success: true, data });
  }),
);

// PUT /api/branches/config — technical admin: enable/disable multi-branch + set modes
router.put(
  '/config',
  requireBranchSetup,
  asyncHandler(async (req, res) => {
    const input = configSchema.parse(req.body);
    const data = await branchService.updateConfig(input);
    res.json({ success: true, data });
  }),
);

// POST /api/branches — technical admin: create a branch
router.post(
  '/',
  requireBranchSetup,
  asyncHandler(async (req, res) => {
    const input = createBranchSchema.parse(req.body);
    const data = await branchService.create(input);
    res.status(201).json({ success: true, data });
  }),
);

// PATCH /api/branches/:id — technical admin: edit a branch
router.patch(
  '/:id',
  requireBranchSetup,
  asyncHandler(async (req, res) => {
    const input = updateBranchSchema.parse(req.body);
    const data = await branchService.update(req.params.id, input);
    res.json({ success: true, data });
  }),
);

// DELETE /api/branches/:id — technical admin: soft-delete (deactivate) a branch
router.delete(
  '/:id',
  requireBranchSetup,
  asyncHandler(async (req, res) => {
    const data = await branchService.deactivate(req.params.id);
    res.json({ success: true, data });
  }),
);

export default router;
