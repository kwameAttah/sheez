import { Request, Response, NextFunction } from 'express';
import type { Timestamp } from 'firebase-admin/firestore';
import { UserRole } from '../constants/enums.js';
import { adminAuth } from '../lib/auth-helpers.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from './errorHandler.js';

export interface FirebaseAuthPayload {
  userId: string; // Firebase uid
  email: string;
  role: UserRole;
  tenantId: string;
  tenantSlug: string;
  impersonating?: boolean;
  superAdminId?: string;
}

declare global {
  namespace Express {
    interface Request {
      user?: {
        id: string;
        email: string;
        name: string;
        role: UserRole;
        // Branch membership (read from the user doc by verifyUser). Empty/absent
        // for legacy users; `allBranches` defaults true for ADMIN.
        branchIds?: string[];
        allBranches?: boolean;
      };
      // Password-age baseline from the user doc (read by verifyUser), consumed by
      // enforcePasswordExpiry so it needn't re-read the doc.
      passwordMeta?: {
        passwordChangedAt?: Timestamp | null;
        createdAt?: Timestamp | null;
      };
      // Denormalized tenants/{id}.billing map (stashed by resolveTenant),
      // consumed by enforceSubscriptionExpiry so it needn't re-read the doc.
      tenantBilling?: import('../lib/billing-state.js').TenantBillingFields | null;
      tenantId?: string;
      tenantSlug?: string;
      // Set by resolveActingTenant when a SYSTEM_ADMIN request carries a valid
      // x-acting-tenant header: the tenant the request ACTS ON. The operator's
      // real identity stays in req.jwtPayload untouched.
      actingTenantId?: string;
      jwtPayload?: FirebaseAuthPayload;
      superAdmin?: {
        id: string;
        email: string;
        name: string;
        role: string;
      };
      impersonating?: boolean;
      superAdminId?: string;
      // Set by agentAuthenticate (BYA onboarding agents, fba_ keys). The
      // request was authenticated by a tenant-bound agent key; req.user is the
      // synthetic agent principal and req.tenantId is FORCED from the key.
      isAgentRequest?: boolean;
      agentKey?: { id: string; name: string; tenantId: string };
    }
  }
}

/**
 * Step 1: Firebase ID token verification.
 *
 * Replaces the old JWT verification. The token is signed by Firebase, custom
 * claims carry tenantId/tenantSlug/role. We DO NOT touch the tenant database
 * here — that happens after `resolveTenant` runs and `verifyUser` reads the
 * user doc.
 */
export const authenticate = async (
  req: Request,
  _res: Response,
  next: NextFunction
) => {
  try {
    // Onboarding agents (fba_ keys) are authenticated by agentAuthenticate
    // before the chain branches. ~45 sub-routers re-mount `authenticate`
    // per-route, so it must recognize an already-authenticated agent request
    // instead of demanding a Firebase token an agent can never present.
    if (req.isAgentRequest && req.user) return next();

    const authHeader = req.headers.authorization;
    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      throw new AppError(401, 'Authentication required');
    }
    const token = authHeader.split(' ')[1];
    if (!token) throw new AppError(401, 'Authentication required');

    let decoded;
    try {
      decoded = await adminAuth().verifyIdToken(token, true);
    } catch (err) {
      const code = (err as { code?: string }).code;
      if (code === 'auth/id-token-expired') throw new AppError(401, 'Token expired');
      if (code === 'auth/id-token-revoked') throw new AppError(401, 'Token revoked');
      throw new AppError(401, 'Invalid token');
    }

    const tenantId = (decoded.tenantId as string) || '';
    const tenantSlug = (decoded.tenantSlug as string) || '';
    const role = (decoded.role as UserRole) || ('CASHIER' as UserRole);

    if (!tenantId) {
      throw new AppError(
        403,
        'User has no tenant assigned. Contact support to complete account setup.'
      );
    }

    const payload: FirebaseAuthPayload = {
      userId: decoded.uid,
      email: decoded.email ?? '',
      role,
      tenantId,
      tenantSlug,
    };
    if (decoded.impersonating) {
      payload.impersonating = true;
      payload.superAdminId = decoded.superAdminId as string;
      req.impersonating = true;
      req.superAdminId = decoded.superAdminId as string;
    }
    req.jwtPayload = payload;
    // Several sub-routers re-mount `authenticate` after the main chain has run
    // resolveActingTenant; preferring the override here keeps the acting tenant
    // from being clobbered back to the operator's own claims mid-chain.
    req.tenantId = req.actingTenantId ?? tenantId;
    req.tenantSlug = tenantSlug;

    next();
  } catch (error) {
    next(error);
  }
};

/**
 * Step 2: Verify the user doc exists and is active in the tenant Firestore.
 * Runs after resolveTenant so getTenantRoot() points at the right tenant.
 */
export const verifyUser = async (
  req: Request,
  _res: Response,
  next: NextFunction
) => {
  try {
    if (!req.jwtPayload) throw new AppError(401, 'Authentication required');

    // Acting on another tenant: the operator has no user doc there — synthesize
    // one from the (verified) real identity instead of reading. Role stays
    // SYSTEM_ADMIN so every requireRole/requirePermission passes and /system +
    // the support Exit control remain reachable mid-session. Tenant audit_logs
    // attribution keeps the operator's real uid via req.user.id.
    if (req.actingTenantId && req.jwtPayload.role === UserRole.SYSTEM_ADMIN) {
      req.user = {
        id: req.jwtPayload.userId,
        email: req.jwtPayload.email,
        name: `Platform staff (${req.jwtPayload.email || req.jwtPayload.userId})`,
        role: UserRole.SYSTEM_ADMIN,
        branchIds: [],
        allBranches: true,
      };
      // No password-age baseline → enforcePasswordExpiry fails open.
      req.passwordMeta = {};
      return next();
    }

    const userDoc = await getTenantRoot()
      .collection('users')
      .doc(req.jwtPayload.userId)
      .get();
    if (!userDoc.exists) throw new AppError(401, 'User not found or inactive');
    const data = userDoc.data() as {
      email: string;
      name: string;
      role: UserRole;
      isActive: boolean;
      branchIds?: string[];
      allBranches?: boolean;
      passwordChangedAt?: Timestamp | null;
      createdAt?: Timestamp | null;
    };
    if (!data.isActive) throw new AppError(401, 'User not found or inactive');

    req.user = {
      id: userDoc.id,
      email: data.email,
      name: data.name,
      role: data.role,
      branchIds: Array.isArray(data.branchIds) ? data.branchIds : [],
      // Admins implicitly span all branches unless explicitly set otherwise.
      allBranches:
        typeof data.allBranches === 'boolean'
          ? data.allBranches
          : data.role === UserRole.ADMIN ||
            data.role === UserRole.OWNER ||
            data.role === UserRole.SYSTEM_ADMIN,
    };
    // Hand the password-age baseline to enforcePasswordExpiry (next in the chain).
    req.passwordMeta = {
      passwordChangedAt: data.passwordChangedAt ?? null,
      createdAt: data.createdAt ?? null,
    };
    next();
  } catch (error) {
    next(error);
  }
};

/**
 * Mint a custom token for super-admin impersonation. Returns a token the
 * client SDK can call `signInWithCustomToken(token)` with — the resulting
 * ID token will carry the super-admin claims.
 *
 * Direct JWT generation is no longer used; this helper preserves the
 * impersonation surface area against the existing super-admin routes.
 */
export const generateImpersonationToken = async (
  uid: string,
  claims: { tenantId: string; tenantSlug: string; role: UserRole; superAdminId: string }
): Promise<string> => {
  return adminAuth().createCustomToken(uid, {
    ...claims,
    impersonating: true,
  });
};

/**
 * Compatibility shims for super-admin code that imports the legacy JWT
 * helpers. The actual JWT minting was removed during the Firebase Auth
 * migration; calling these throws so the breakage is loud rather than
 * silent. Tenant-facing auth no longer touches them.
 */
export type JwtPayload = FirebaseAuthPayload;

export const generateToken = (..._args: unknown[]): never => {
  throw new Error(
    'Legacy JWT generation has been removed. Super-admin code that called ' +
      'generateToken needs to be migrated to mint Firebase custom tokens via ' +
      'generateImpersonationToken or the super-admin custom-token endpoint.'
  );
};
