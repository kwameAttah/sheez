import { Router } from 'express';
import { z } from 'zod';
import { UserRole } from '../constants/enums.js';
import { userService } from '../services/user.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';

const router = Router();

const createUserSchema = z.object({
  email: z.string().email(),
  password: z.string().min(6),
  name: z.string().min(1),
  phone: z.string().optional(),
  role: z.nativeEnum(UserRole).optional(),
  branchIds: z.array(z.string()).optional(),
  allBranches: z.boolean().optional(),
});

const updateUserSchema = z.object({
  email: z.string().email().optional(),
  name: z.string().min(1).optional(),
  phone: z.string().optional(),
  role: z.nativeEnum(UserRole).optional(),
  isActive: z.boolean().optional(),
  branchIds: z.array(z.string()).optional(),
  allBranches: z.boolean().optional(),
});

// SYSTEM_ADMIN is the platform-staff role: only an existing SYSTEM_ADMIN may
// mint or promote one. Without this, an owner could self-escalate past every
// system-only gate (feature flags, API keys) by creating a SYSTEM_ADMIN user.
function assertCanAssignRole(role: UserRole | undefined, callerRole: UserRole) {
  if (role === UserRole.SYSTEM_ADMIN && callerRole !== UserRole.SYSTEM_ADMIN) {
    throw new AppError(403, 'Only a System Admin can assign the System Admin role');
  }
}

// Existing SYSTEM_ADMIN accounts are equally off-limits: editing, deactivating
// or password-resetting one would let an owner demote or take over the
// platform-staff account instead of creating a new one.
async function assertCanTouchTarget(targetId: string, callerRole: UserRole) {
  if (callerRole === UserRole.SYSTEM_ADMIN) return;
  const target = (await userService.getById(targetId)) as { role?: UserRole } | null;
  if (target?.role === UserRole.SYSTEM_ADMIN) {
    throw new AppError(403, 'System Admin accounts can only be managed by a System Admin');
  }
}

// A SYSTEM_ADMIN (platform-staff) account is embedded inside a tenant but must
// stay invisible to that tenant's own users: only another SYSTEM_ADMIN may see
// one in the Users list or fetch it by id. This mirrors assertCanTouchTarget,
// which already blocks a tenant admin from managing a SYSTEM_ADMIN.
/**
 * Nobody sees platform staff on a store's Users page — not even platform staff
 * themselves inside a support session.
 *
 * SYSTEM_ADMIN accounts are OURS: they are anchored to one tenant only because
 * Auth claims have to point somewhere (`loadUser` reads
 * `tenants/{claims.tenantId}/users/{uid}`), not because they work there. Listing
 * them beside a shop's cashiers made them look like the shop's staff, inflated
 * its user count, and invited someone to "tidy up" the account that keeps the
 * System console reachable. They are managed from the console, never from here.
 *
 * This is presentation only — `assertCanTouchTarget` still governs who may
 * mutate one, and provisioning still creates them.
 */
function callerSeesSystemAdmins() {
  return false;
}

// GET /api/users
router.get(
  '/',
  authenticate,
  requirePermission('users.view'),
  asyncHandler(async (req, res) => {
    const { search, role, isActive } = req.query;
    const all = await userService.list({
      search: search as string,
      role: role as UserRole,
      isActive: isActive === 'true' ? true : isActive === 'false' ? false : undefined,
    });
    const users = callerSeesSystemAdmins()
      ? all
      : all.filter((u) => u.role !== UserRole.SYSTEM_ADMIN);
    res.json({ success: true, data: users });
  })
);

// GET /api/users/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('users.view'),
  asyncHandler(async (req, res) => {
    const user = await userService.getById(req.params.id);
    // Platform-staff accounts are hidden from tenant users — behave as if the
    // account does not exist (404) rather than 403, so its existence isn't leaked.
    if (!callerSeesSystemAdmins() && user.role === UserRole.SYSTEM_ADMIN) {
      throw new AppError(404, 'User not found');
    }
    res.json({ success: true, data: user });
  })
);

// POST /api/users
router.post(
  '/',
  authenticate,
  requirePermission('users.create'),
  asyncHandler(async (req, res) => {
    const input = createUserSchema.parse(req.body);
    assertCanAssignRole(input.role, req.user!.role);
    const user = await userService.create(input);
    res.status(201).json({ success: true, data: user });
  })
);

// PUT /api/users/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('users.edit'),
  asyncHandler(async (req, res) => {
    const input = updateUserSchema.parse(req.body);
    assertCanAssignRole(input.role, req.user!.role);
    await assertCanTouchTarget(String(req.params.id), req.user!.role);
    const user = await userService.update(req.params.id, input);
    res.json({ success: true, data: user });
  })
);

// DELETE /api/users/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('users.delete'),
  asyncHandler(async (req, res) => {
    await assertCanTouchTarget(String(req.params.id), req.user!.role);
    const result = await userService.deactivate(req.params.id);
    res.json({ success: true, data: result });
  })
);

// POST /api/users/:id/reset-password
router.post(
  '/:id/reset-password',
  authenticate,
  requirePermission('users.edit'),
  asyncHandler(async (req, res) => {
    const { password } = z.object({ password: z.string().min(6) }).parse(req.body);
    await assertCanTouchTarget(String(req.params.id), req.user!.role);
    const result = await userService.resetPassword(req.params.id, password);
    res.json({ success: true, data: result });
  })
);

export default router;
