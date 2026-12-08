import { getAuth } from 'firebase-admin/auth';
import { UserRole } from '../constants/enums.js';
import { initializeApp, getApps, applicationDefault } from 'firebase-admin/app';

/**
 * Firebase Auth helpers. Uses the default firebase-admin app initialized in
 * lib/firestore.ts; if neither file has triggered initializeApp() yet (e.g.
 * unit-test contexts), initialize a minimal default app here.
 */
function ensureDefaultApp() {
  if (!getApps().some((a) => a.name === '[DEFAULT]')) {
    initializeApp({
      credential: applicationDefault(),
      projectId: 'sheez-app',
    });
  }
}

export function adminAuth() {
  ensureDefaultApp();
  return getAuth();
}

export interface CustomClaims {
  tenantId: string;
  tenantSlug: string;
  role: UserRole;
}

/**
 * Set custom claims on a user. Claim changes only propagate after the
 * client refreshes its ID token (≤1 hour by default), or when we explicitly
 * `revokeRefreshTokens(uid)` to force a re-auth.
 */
export async function setUserClaims(uid: string, claims: CustomClaims): Promise<void> {
  await adminAuth().setCustomUserClaims(uid, claims);
}

export async function revokeUser(uid: string): Promise<void> {
  await adminAuth().revokeRefreshTokens(uid);
}
