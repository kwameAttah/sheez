import { FieldValue } from 'firebase-admin/firestore';
import { UserRole } from '../constants/enums.js';
import { adminAuth } from '../lib/auth-helpers.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { settingsService } from './settings.service.js';
import { isPasswordExpired } from '../lib/password-expiry.js';

/**
 * Login is now performed client-side via the Firebase Auth Web SDK
 * (`signInWithEmailAndPassword`). The backend's job in this service is:
 *
 *  - `getMe(uid)`        — return the user doc for the authenticated user
 *  - `changePassword`    — verify current password (re-authenticate via
 *                          Firebase REST), then set a new password
 *  - `forceChangePassword` — admin-set new password without verifying old
 *  - `sendPasswordReset` — generate a Firebase password-reset link
 *
 * The legacy multi-tenant `login` and tenant-picker flow is gone: each user
 * has exactly one tenant in their Firebase custom claims, set at user
 * creation by `userService.create`. The 2 production tenants (Rigazi Bites
 * + Somerton Valley) each have their own users; emails do not overlap.
 */

export interface ChangePasswordInput {
  currentPassword: string;
  newPassword: string;
}

interface UserDoc {
  email: string;
  name: string;
  phone: string | null;
  role: UserRole;
  isActive: boolean;
  mustChangePassword: boolean;
  passwordChangedAt?: FirebaseFirestore.Timestamp | null;
  createdAt: FirebaseFirestore.Timestamp;
  lastLoginAt: FirebaseFirestore.Timestamp | null;
}

function users() {
  return getTenantRoot().collection('users');
}

async function verifyCurrentPassword(email: string, currentPassword: string): Promise<void> {
  // The Admin SDK does not expose password verification. Use the Firebase Auth
  // REST endpoint instead. This requires FIREBASE_WEB_API_KEY (the public web
  // API key from the project's web SDK config).
  const apiKey = process.env.FIREBASE_WEB_API_KEY;
  if (!apiKey) {
    throw new AppError(
      500,
      'FIREBASE_WEB_API_KEY is not configured. Cannot verify current password.'
    );
  }
  const url = `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${apiKey}`;
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password: currentPassword, returnSecureToken: false }),
  });
  if (!res.ok) {
    throw new AppError(400, 'Current password is incorrect');
  }
}

export const authService = {
  async getMe(userId: string) {
    const doc = await users().doc(userId).get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    const data = doc.data() as UserDoc;
    const expiryDays = await settingsService.getPasswordExpiryDays();
    const passwordExpired = isPasswordExpired(
      { passwordChangedAt: data.passwordChangedAt ?? null, createdAt: data.createdAt },
      expiryDays,
      Date.now()
    );
    return {
      id: doc.id,
      email: data.email,
      name: data.name,
      phone: data.phone,
      role: data.role,
      isActive: data.isActive,
      mustChangePassword: data.mustChangePassword,
      // True once the tenant's expiry policy has elapsed for this user. The
      // client redirects to the change-password screen (old + new) on this flag.
      passwordExpired,
      createdAt: data.createdAt.toDate(),
      lastLoginAt: data.lastLoginAt?.toDate() ?? null,
    };
  },

  async changePassword(userId: string, input: ChangePasswordInput) {
    const doc = await users().doc(userId).get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    const data = doc.data() as UserDoc;

    await verifyCurrentPassword(data.email, input.currentPassword);
    await adminAuth().updateUser(userId, { password: input.newPassword });
    await users().doc(userId).update({
      mustChangePassword: false,
      // Restamp the expiry baseline so the reset clears the expired state.
      passwordChangedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { message: 'Password changed successfully' };
  },

  async forceChangePassword(userId: string, newPassword: string) {
    const doc = await users().doc(userId).get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    await adminAuth().updateUser(userId, { password: newPassword });
    await users().doc(userId).update({
      mustChangePassword: false,
      passwordChangedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { message: 'Password changed successfully' };
  },

  /**
   * Generates a Firebase password-reset link. The caller is responsible for
   * sending it via their email channel — the Admin SDK does not send mail
   * unless ActionCodeSettings configure a custom email provider.
   */
  async sendPasswordReset(email: string) {
    try {
      const link = await adminAuth().generatePasswordResetLink(email);
      return { link };
    } catch (err) {
      const code = (err as { code?: string }).code;
      if (code === 'auth/user-not-found') {
        // Don't reveal whether the email exists.
        return { link: null };
      }
      throw err;
    }
  },

  /**
   * Update lastLoginAt on the user doc. Called by a small `/auth/touch`
   * endpoint that the SPA hits after a successful client-side sign-in.
   */
  async recordLogin(userId: string) {
    await users()
      .doc(userId)
      .update({
        lastLoginAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      })
      .catch(() => {
        // user doc may not exist if we haven't ETL'd yet — log and ignore.
      });
  },
};
