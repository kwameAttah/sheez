import { Request, Response, NextFunction } from 'express';
import { AppError } from './errorHandler.js';
import { deriveBillingState, resolveBillingFields } from '../lib/billing-state.js';
import { branchService } from '../services/branch.service.js';
import { getBranchId } from '../lib/tenant-context.js';
import { UserRole } from '../constants/enums.js';

/**
 * Hard-enforces subscription/trial expiry, after the configured grace period has
 * run out. Runs LAST in the authenticated chain — after `resolveBranch` — so the
 * active branch is known: a store on PER_BRANCH billing blocks only the branch
 * whose subscription lapsed (requests carrying its `x-branch-id`), while paid
 * branches keep working. On CENTRAL billing it blocks the whole tenant, exactly
 * as before. The tenant billing map is stashed on `req.tenantBilling` by
 * `resolveTenant` (zero extra reads); the effective fields are resolved per
 * branch via `resolveBillingFields`.
 *
 * Exemptions, so a blocked store can always pay its way back in and platform
 * staff can always fix dates:
 *  - `/subscription*` — the tenant-facing status + checkout + verify surface
 *  - `/system*`       — the SYSTEM_ADMIN console (edits the dates)
 *  - `/auth*`         — defensive; /auth is mounted outside this chain
 *  - SYSTEM_ADMIN requests bypass entirely, whatever the path.
 *
 * An unconfigured billing map (or per-branch entry) → never blocked (fail-open).
 * Responds 403 with code `SUBSCRIPTION_EXPIRED` so the client can route to the
 * Subscription page instead of erroring in place.
 */
const EXEMPT_PREFIXES = ['/subscription', '/system', '/auth'];

export function isBillingExempt(path: string): boolean {
  return EXEMPT_PREFIXES.some((p) => path === p || path.startsWith(`${p}/`));
}

export const enforceSubscriptionExpiry = async (
  req: Request,
  _res: Response,
  next: NextFunction
) => {
  try {
    if (isBillingExempt(req.path)) return next();
    if (req.jwtPayload?.role === UserRole.SYSTEM_ADMIN) return next();

    const cfg = await branchService.getConfig(); // cached ~30s
    const effective = resolveBillingFields(req.tenantBilling, cfg.billingMode, getBranchId());
    const state = deriveBillingState(effective, Date.now());
    if (state.blocked) {
      throw new AppError(
        403,
        'Your subscription has expired and access is paused. Renew it from Settings → Subscription to continue.',
        true,
        'SUBSCRIPTION_EXPIRED'
      );
    }
    next();
  } catch (error) {
    if (error instanceof AppError) return next(error);
    // Never lock a tenant out on an incidental compute failure.
    next();
  }
};
