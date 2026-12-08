import { Router } from 'express';
import { z } from 'zod';
import { authService } from '../services/auth.service.js';
import { userService } from '../services/user.service.js';
import { auditService } from '../services/audit.service.js';
import { authenticate, verifyUser } from '../middleware/auth.js';
import { resolveTenant } from '../middleware/resolveTenant.js';
import { asyncHandler } from '../middleware/errorHandler.js';

/**
 * Auth routes after the Firebase Auth migration:
 *
 * - Login is performed CLIENT-SIDE via the Firebase Auth Web SDK
 *   (`signInWithEmailAndPassword`). The backend no longer mints JWTs.
 *
 * - The remaining server-side endpoints operate on an already-authenticated
 *   request (the SPA sends the Firebase ID token in `Authorization`).
 */

const router = Router();

const changePasswordSchema = z.object({
  currentPassword: z.string().min(1),
  newPassword: z.string().min(6),
});

const forceChangePasswordSchema = z.object({
  newPassword: z.string().min(6),
});

const resetPasswordRequestSchema = z.object({
  email: z.string().email(),
});

const adminResetPasswordSchema = z.object({
  userId: z.string().min(1),
  newPassword: z.string().min(6),
});

// POST /api/auth/password-reset — public; sends a Firebase password-reset link.
// Always responds 200 to avoid revealing which emails exist.
router.post(
  '/password-reset',
  asyncHandler(async (req, res) => {
    const { email } = resetPasswordRequestSchema.parse(req.body);
    await authService.sendPasswordReset(email);
    res.json({ success: true, message: 'If the email exists, a reset link has been sent.' });
  })
);

// All routes below require the full Firebase-Auth-backed middleware chain.
const tenantAuth = [authenticate, resolveTenant, verifyUser];

// POST /api/auth/touch — record lastLoginAt after a successful client sign-in.
router.post(
  '/touch',
  ...tenantAuth,
  asyncHandler(async (req, res) => {
    await authService.recordLogin(req.user!.id);
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: 'LOGIN',
      category: 'AUTH',
      ipAddress:
        (typeof req.headers['x-forwarded-for'] === 'string'
          ? req.headers['x-forwarded-for'].split(',')[0].trim()
          : undefined) || req.ip || null,
    });
    res.json({ success: true });
  })
);

// POST /api/auth/logout — Firebase Auth sign-out is client-side; this is
// retained as a no-op for clients still posting to it during the rollout.
router.post(
  '/logout',
  ...tenantAuth,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, message: 'Logged out successfully' });
  })
);

// GET /api/auth/me
router.get(
  '/me',
  ...tenantAuth,
  asyncHandler(async (req, res) => {
    const user = await authService.getMe(req.user!.id);
    res.json({ success: true, data: user });
  })
);

// POST /api/auth/change-password — verifies current password via Firebase
// REST and sets a new one.
router.post(
  '/change-password',
  ...tenantAuth,
  asyncHandler(async (req, res) => {
    const input = changePasswordSchema.parse(req.body);
    const result = await authService.changePassword(req.user!.id, input);
    res.json({ success: true, data: result });
  })
);

// POST /api/auth/force-change-password — used by the "must change password"
// flow on first login. Skips the current-password check.
router.post(
  '/force-change-password',
  ...tenantAuth,
  asyncHandler(async (req, res) => {
    const input = forceChangePasswordSchema.parse(req.body);
    const result = await authService.forceChangePassword(req.user!.id, input.newPassword);
    res.json({ success: true, data: result });
  })
);

// POST /api/auth/admin-reset-password — super-admin/manager flow to reset
// another user's password (replaces the legacy reset-password-with-token
// JWT flow). Authorization is enforced upstream by permissionGuard on the
// caller's role.
router.post(
  '/admin-reset-password',
  ...tenantAuth,
  asyncHandler(async (req, res) => {
    const input = adminResetPasswordSchema.parse(req.body);
    const result = await userService.resetPassword(input.userId, input.newPassword);
    res.json({ success: true, data: result });
  })
);

export default router;
