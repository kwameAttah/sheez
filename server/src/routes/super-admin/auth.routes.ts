import { Router } from 'express';
import { z } from 'zod';
import { superAuthService } from '../../services/super-admin/super-auth.service.js';
import { authenticateSuperAdmin } from '../../middleware/superAuth.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const loginSchema = z.object({
  email: z.string().email(),
  password: z.string().min(1),
});

const changePasswordSchema = z.object({
  currentPassword: z.string().min(1),
  newPassword: z.string().min(8, 'Password must be at least 8 characters'),
});

// POST /super-admin/auth/login
router.post(
  '/login',
  asyncHandler(async (req, res) => {
    const { email, password } = loginSchema.parse(req.body);
    const result = await superAuthService.login(email, password);
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/auth/me
router.get(
  '/me',
  authenticateSuperAdmin,
  asyncHandler(async (req, res) => {
    const result = await superAuthService.getMe(req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/auth/change-password
router.post(
  '/change-password',
  authenticateSuperAdmin,
  asyncHandler(async (req, res) => {
    const { currentPassword, newPassword } = changePasswordSchema.parse(req.body);
    const result = await superAuthService.changePassword(
      req.superAdmin!.id,
      currentPassword,
      newPassword,
    );
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/auth/force-change-password
const forceChangePasswordSchema = z.object({
  newPassword: z.string().min(8, 'Password must be at least 8 characters'),
});

router.post(
  '/force-change-password',
  authenticateSuperAdmin,
  asyncHandler(async (req, res) => {
    const { newPassword } = forceChangePasswordSchema.parse(req.body);
    const result = await superAuthService.forceChangePassword(req.superAdmin!.id, newPassword);
    res.json({ success: true, data: result });
  })
);

export default router;
