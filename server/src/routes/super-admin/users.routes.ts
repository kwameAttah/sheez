import { Router } from 'express';
import { z } from 'zod';
import bcrypt from 'bcryptjs';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { requireSuperAdminRole } from '../../middleware/superAuth.js';
import { asyncHandler, AppError } from '../../middleware/errorHandler.js';
import { auditService } from '../../services/super-admin/audit.service.js';

const router = Router();

// All routes require OWNER role
router.use(requireSuperAdminRole('OWNER'));

function superAdmins() {
  return appDb().collection('platform_super_admins');
}
function saToDto(id: string, d: any) {
  return {
    id,
    email: d.email,
    name: d.name,
    role: d.role,
    isActive: d.isActive,
    mfaEnabled: d.mfaEnabled ?? false,
    lastLoginAt: d.lastLoginAt?.toDate?.() ?? null,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}

const createUserSchema = z.object({
  email: z.string().email(),
  password: z.string().min(8, 'Password must be at least 8 characters'),
  name: z.string().min(1).max(200),
  role: z.enum(['OWNER', 'SUPPORT', 'BILLING']),
});

const updateUserSchema = z.object({
  name: z.string().min(1).max(200).optional(),
  email: z.string().email().optional(),
  password: z.string().min(8, 'Password must be at least 8 characters').optional(),
  role: z.enum(['OWNER', 'SUPPORT', 'BILLING']).optional(),
  isActive: z.boolean().optional(),
});

// GET /super-admin/users
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const snap = await superAdmins().get();
    const users = snap.docs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .sort((a, b) => (a.data.createdAt?.toMillis?.() ?? 0) - (b.data.createdAt?.toMillis?.() ?? 0))
      .map((u) => saToDto(u.id, u.data));
    res.json({ success: true, data: users });
  }),
);

// POST /super-admin/users
router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createUserSchema.parse(req.body);
    const email = input.email.toLowerCase().trim();

    const dup = await superAdmins().where('emailLower', '==', email).limit(1).get();
    if (!dup.empty) throw new AppError(409, 'A super admin with this email already exists');

    const hashedPassword = await bcrypt.hash(input.password, 10);
    const now = FieldValue.serverTimestamp();
    const ref = superAdmins().doc();
    await ref.set({
      email,
      emailLower: email,
      password: hashedPassword,
      name: input.name.trim(),
      role: input.role,
      isActive: true,
      mustChangePassword: true,
      mfaEnabled: false,
      mfaSecret: null,
      lastLoginAt: null,
      createdAt: now,
      updatedAt: now,
    });
    const user = saToDto(ref.id, (await ref.get()).data());

    await auditService.log('SUPER_ADMIN', 'CREATE', req.superAdmin!.id, undefined, undefined, {
      userId: ref.id,
      email: user.email,
      role: user.role,
    });
    res.status(201).json({ success: true, data: user });
  }),
);

// PATCH /super-admin/users/:id
router.patch(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateUserSchema.parse(req.body);
    const ref = superAdmins().doc(req.params.id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Super admin not found');
    const existing = doc.data() as any;

    if (input.isActive === false && req.params.id === req.superAdmin!.id) {
      throw new AppError(400, 'You cannot deactivate your own account');
    }
    if (input.role && input.role !== existing.role && req.params.id === req.superAdmin!.id) {
      throw new AppError(400, 'You cannot change your own role');
    }

    if (input.email && input.email.toLowerCase() !== existing.email) {
      const taken = await superAdmins().where('emailLower', '==', input.email.toLowerCase()).limit(1).get();
      if (!taken.empty) throw new AppError(409, 'A super admin with this email already exists');
    }

    const previousValue: any = {};
    const newValue: any = {};
    if (input.name && input.name !== existing.name) {
      previousValue.name = existing.name;
      newValue.name = input.name;
    }
    if (input.email && input.email.toLowerCase() !== existing.email) {
      previousValue.email = existing.email;
      newValue.email = input.email.toLowerCase();
    }
    if (input.password) newValue.passwordChanged = true;
    if (input.role && input.role !== existing.role) {
      previousValue.role = existing.role;
      newValue.role = input.role;
    }
    if (input.isActive !== undefined && input.isActive !== existing.isActive) {
      previousValue.isActive = existing.isActive;
      newValue.isActive = input.isActive;
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) patch.name = input.name.trim();
    if (input.email !== undefined) {
      patch.email = input.email.toLowerCase().trim();
      patch.emailLower = input.email.toLowerCase().trim();
    }
    if (input.password) patch.password = await bcrypt.hash(input.password, 10);
    if (input.role !== undefined) patch.role = input.role;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    await ref.set(patch, { merge: true });

    const user = saToDto(req.params.id, (await ref.get()).data());
    if (Object.keys(newValue).length > 0) {
      await auditService.log('SUPER_ADMIN', 'UPDATE', req.superAdmin!.id, undefined, previousValue, newValue);
    }
    res.json({ success: true, data: user });
  }),
);

// POST /super-admin/users/:id/reset-password
const resetPasswordSchema = z.object({
  password: z.string().min(8, 'Password must be at least 8 characters'),
});

router.post(
  '/:id/reset-password',
  asyncHandler(async (req, res) => {
    const { password } = resetPasswordSchema.parse(req.body);
    if (req.params.id === req.superAdmin!.id) {
      throw new AppError(400, 'You cannot reset your own password via this endpoint');
    }
    const ref = superAdmins().doc(req.params.id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Super admin not found');
    const existing = doc.data() as any;

    await ref.set(
      { password: await bcrypt.hash(password, 10), mustChangePassword: true, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log('SUPER_ADMIN', 'RESET_PASSWORD', req.superAdmin!.id, undefined, undefined, {
      userId: req.params.id,
      email: existing.email,
    });
    res.json({ success: true, data: { message: 'Password reset successfully' } });
  }),
);

// DELETE /super-admin/users/:id (soft delete — deactivate)
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    if (req.params.id === req.superAdmin!.id) {
      throw new AppError(400, 'You cannot delete your own account');
    }
    const ref = superAdmins().doc(req.params.id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Super admin not found');
    const existing = doc.data() as any;

    await ref.set({ isActive: false, updatedAt: FieldValue.serverTimestamp() }, { merge: true });

    await auditService.log(
      'SUPER_ADMIN',
      'DELETE',
      req.superAdmin!.id,
      undefined,
      { email: existing.email, role: existing.role },
      { isActive: false },
    );
    res.json({ success: true, data: { message: 'Super admin deactivated successfully' } });
  }),
);

export default router;
