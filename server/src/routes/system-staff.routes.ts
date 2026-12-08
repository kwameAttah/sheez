import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';
import { AuditCategory } from '../constants/enums.js';
import { logSystemEventFromReq } from '../lib/system-audit.js';
import {
  platformStaffService,
  sanitizeGrants,
  STAFF_SECTIONS,
} from '../services/platform-staff.service.js';

/**
 * Platform staff management (Console → Staff). Mounted from system.routes.ts
 * AFTER requireRole(SYSTEM_ADMIN) + staffGrantsGate — so reaching these
 * endpoints already required the caller to hold staff:read/edit (or be a
 * legacy/flagged superuser). One extra rule lives here: nobody edits their
 * OWN staff row (no self-deactivation, no self-privilege games).
 */

const router = Router();

const grantsSchema = z.record(z.string(), z.record(z.string(), z.boolean())).optional();

// GET /api/system/staff — the registry.
router.get(
  '/staff',
  asyncHandler(async (_req, res) => {
    const data = await platformStaffService.list();
    res.json({ success: true, data });
  }),
);

// GET /api/system/staff/me — own access; the app shell renders the sidebar
// from it. Exempted from the section check in staffGrantsGate.
router.get(
  '/staff/me',
  asyncHandler(async (req, res) => {
    const access = await platformStaffService.getAccess(req.jwtPayload!.userId);
    res.json({
      success: true,
      data: {
        superuser: access.superuser,
        isActive: access.isActive,
        managed: access.exists,
        grants: access.grants,
        sections: STAFF_SECTIONS,
      },
    });
  }),
);

const createStaffSchema = z.object({
  name: z.string().trim().min(2).max(120),
  email: z.string().trim().email(),
  superuser: z.boolean().optional(),
  grants: grantsSchema,
});

// POST /api/system/staff — create; temp password returned exactly once.
router.post(
  '/staff',
  asyncHandler(async (req, res) => {
    const input = createStaffSchema.parse(req.body);
    const jwt = req.jwtPayload!;
    const result = await platformStaffService.create(
      {
        name: input.name!,
        email: input.email!,
        superuser: input.superuser === true,
        grants: sanitizeGrants(input.grants),
      },
      {
        uid: jwt.userId,
        email: jwt.email || null,
        tenantId: jwt.tenantId,
        tenantSlug: jwt.tenantSlug,
      },
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.SUPER_ADMIN,
      action: 'STAFF_CREATE',
      newValue: {
        uid: result.staff.uid,
        email: result.staff.email,
        superuser: result.staff.superuser,
      },
    });
    res.status(201).json({ success: true, data: result });
  }),
);

const uidSchema = z.object({ uid: z.string().min(1).max(128) });

const adoptStaffSchema = z.object({
  name: z.string().trim().min(2).max(120).optional(),
  superuser: z.boolean().optional(),
  grants: grantsSchema,
});

// POST /api/system/staff/:uid/adopt — bring an ORIGINAL operator under
// managed RBAC. Adopting YOURSELF is allowed only as superuser (you can
// never limit your own access; another admin trims it afterwards).
router.post(
  '/staff/:uid/adopt',
  asyncHandler(async (req, res) => {
    const { uid } = uidSchema.parse(req.params);
    const input = adoptStaffSchema.parse(req.body);
    const superuser = input.superuser === true;
    if (uid === req.jwtPayload!.userId && !superuser) {
      throw new AppError(
        400,
        'You can bring yourself under management only as a superuser — another staff admin can adjust your grants afterwards.',
      );
    }
    const data = await platformStaffService.adopt(
      uid,
      { superuser, grants: sanitizeGrants(input.grants), name: input.name },
      { uid: req.jwtPayload!.userId, email: req.jwtPayload!.email || null },
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.SUPER_ADMIN,
      action: 'STAFF_ADOPT',
      newValue: { uid, superuser },
    });
    res.status(201).json({ success: true, data });
  }),
);

const updateStaffSchema = z.object({
  name: z.string().trim().min(2).max(120).optional(),
  superuser: z.boolean().optional(),
  grants: grantsSchema,
  isActive: z.boolean().optional(),
});

// PATCH /api/system/staff/:uid — grants replace wholesale when sent.
router.patch(
  '/staff/:uid',
  asyncHandler(async (req, res) => {
    const { uid } = uidSchema.parse(req.params);
    if (uid === req.jwtPayload!.userId) {
      throw new AppError(400, 'You cannot edit your own staff account — ask another staff admin.');
    }
    const input = updateStaffSchema.parse(req.body);
    const data = await platformStaffService.update(uid, {
      name: input.name,
      superuser: input.superuser,
      grants: input.grants !== undefined ? sanitizeGrants(input.grants) : undefined,
      isActive: input.isActive,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.SUPER_ADMIN,
      action: 'STAFF_UPDATE',
      newValue: {
        uid,
        ...(input.isActive !== undefined ? { isActive: input.isActive } : {}),
        ...(input.superuser !== undefined ? { superuser: input.superuser } : {}),
        ...(input.grants !== undefined ? { grantsChanged: true } : {}),
      },
    });
    res.json({ success: true, data });
  }),
);

/**
 * Two irreversible lifecycle actions, both refusing the caller's own account
 * and the LAST remaining platform account — the platform must never be left
 * with nobody who can administer it.
 */
async function assertRemovable(req: { jwtPayload?: { userId: string } }, uid: string) {
  if (uid === req.jwtPayload!.userId) {
    throw new AppError(
      400,
      "You cannot remove your own access — sign in as the account you're keeping first, then remove this one.",
    );
  }
  const remaining = await platformStaffService.countPlatformAccounts(uid);
  if (remaining < 1) {
    throw new AppError(400, 'This is the last platform account — the console would be unreachable.');
  }
}

// POST /api/system/staff/:uid/revoke — keep the person, drop platform access
// (SYSTEM_ADMIN → ADMIN of their home store; tokens revoked immediately).
router.post(
  '/staff/:uid/revoke',
  asyncHandler(async (req, res) => {
    const { uid } = uidSchema.parse(req.params);
    await assertRemovable(req, uid);
    const data = await platformStaffService.revokePlatformAccess(uid);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUPER_ADMIN,
      action: 'STAFF_REVOKE_PLATFORM',
      newValue: { uid, email: data.email },
    });
    res.json({ success: true, data });
  }),
);

// DELETE /api/system/staff/:uid — delete the account outright (Auth user,
// user doc, registry row, email lookups). Irreversible.
router.delete(
  '/staff/:uid',
  asyncHandler(async (req, res) => {
    const { uid } = uidSchema.parse(req.params);
    await assertRemovable(req, uid);
    const data = await platformStaffService.deleteAccount(uid);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUPER_ADMIN,
      action: 'STAFF_DELETE',
      newValue: { uid, email: data.email, tenantSlug: data.tenantSlug },
    });
    res.json({ success: true, data });
  }),
);

// POST /api/system/staff/:uid/reset-password — fresh temp password, once.
router.post(
  '/staff/:uid/reset-password',
  asyncHandler(async (req, res) => {
    const { uid } = uidSchema.parse(req.params);
    if (uid === req.jwtPayload!.userId) {
      throw new AppError(400, 'Reset your own password from the app\'s change-password flow.');
    }
    const data = await platformStaffService.resetPassword(uid);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUPER_ADMIN,
      action: 'STAFF_RESET_PASSWORD',
      newValue: { uid },
    });
    res.json({ success: true, data });
  }),
);

export default router;
