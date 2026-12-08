import bcrypt from 'bcryptjs';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { generateSuperAdminToken } from '../../middleware/superAuth.js';
import { AppError } from '../../middleware/errorHandler.js';

function superAdmins() {
  return appDb().collection('platform_super_admins');
}

export const superAuthService = {
  async login(email: string, password: string) {
    const normalizedEmail = email.toLowerCase().trim();

    const snap = await superAdmins().where('emailLower', '==', normalizedEmail).limit(1).get();
    if (snap.empty) throw new AppError(401, 'Invalid email or password');

    const ref = snap.docs[0].ref;
    const sa = snap.docs[0].data() as any;
    if (!sa.isActive) throw new AppError(401, 'Account is deactivated');

    const isValidPassword = await bcrypt.compare(password, sa.password);
    if (!isValidPassword) throw new AppError(401, 'Invalid email or password');

    await ref.set({ lastLoginAt: FieldValue.serverTimestamp() }, { merge: true });

    const token = generateSuperAdminToken({ superAdminId: ref.id, email: sa.email, role: sa.role });

    return {
      token,
      admin: {
        id: ref.id,
        email: sa.email,
        name: sa.name,
        role: sa.role,
        mustChangePassword: sa.mustChangePassword,
      },
    };
  },

  async changePassword(superAdminId: string, currentPassword: string, newPassword: string) {
    const ref = superAdmins().doc(superAdminId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Super admin not found');
    const sa = doc.data() as any;

    const isValidPassword = await bcrypt.compare(currentPassword, sa.password);
    if (!isValidPassword) throw new AppError(400, 'Current password is incorrect');

    const hashedPassword = await bcrypt.hash(newPassword, 10);
    await ref.set({ password: hashedPassword, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { message: 'Password changed successfully' };
  },

  async getMe(superAdminId: string) {
    const doc = await superAdmins().doc(superAdminId).get();
    if (!doc.exists) throw new AppError(404, 'Super admin not found');
    const sa = doc.data() as any;
    return {
      id: doc.id,
      email: sa.email,
      name: sa.name,
      role: sa.role,
      isActive: sa.isActive,
      mustChangePassword: sa.mustChangePassword,
      mfaEnabled: sa.mfaEnabled,
      lastLoginAt: sa.lastLoginAt?.toDate?.() ?? null,
      createdAt: sa.createdAt?.toDate?.() ?? null,
    };
  },

  async forceChangePassword(superAdminId: string, newPassword: string) {
    const hashedPassword = await bcrypt.hash(newPassword, 10);
    await superAdmins()
      .doc(superAdminId)
      .set(
        { password: hashedPassword, mustChangePassword: false, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    return { message: 'Password changed successfully' };
  },
};
