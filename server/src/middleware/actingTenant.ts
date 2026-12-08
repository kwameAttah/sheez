import { Request, Response, NextFunction } from 'express';
import { UserRole } from '../constants/enums.js';
import { supportWriteGate } from './staffGrants.js';

// Tenant doc ids are Firestore auto-ids / slugs; anything else is garbage.
const TENANT_ID_RE = /^[A-Za-z0-9_-]{1,64}$/;

/**
 * Support / console tenant override — the foundation of "act on another tenant".
 *
 * A SYSTEM_ADMIN request may carry `x-acting-tenant: <tenantId>`; when it does,
 * the rest of the chain (resolveTenant → tenantStorage → every service) runs
 * against that tenant instead of the operator's own. The header is a SELECTOR,
 * not a credential — it is honoured ONLY when the REAL Firebase session role is
 * SYSTEM_ADMIN (a platform admin may already reach any tenant, so the header
 * needs no signature; on any other session it is a dead-silent no-op).
 *
 * `req.jwtPayload` is never touched: it always carries the operator's real
 * identity ("getRealUser()"), which is what /auth/me, the /system role guard,
 * the support start/stop endpoints, and audit attribution all read.
 *
 * Mounted AFTER `trackActivity` (so activity bumps the operator's own tenant,
 * never polluting the target's last-active signal) and BEFORE `resolveTenant`.
 * `authenticate` cooperates by preferring `req.actingTenantId` when sub-routers
 * re-mount it later in the chain.
 */
export const resolveActingTenant = (req: Request, res: Response, next: NextFunction) => {
  const raw = req.headers['x-acting-tenant'];
  if (typeof raw !== 'string' || !raw.trim()) return next();
  // Forged header on a non-platform session: ignore entirely.
  if (req.jwtPayload?.role !== UserRole.SYSTEM_ADMIN) return next();

  const target = raw.trim();
  if (!TENANT_ID_RE.test(target)) return next();
  // Acting on your own tenant is just... being yourself. Keep behaviour
  // byte-identical to a header-less request.
  if (target === req.jwtPayload.tenantId) return next();

  req.actingTenantId = target;
  req.tenantId = target; // resolveTenant + direct req.tenantId readers follow the target
  // Atomic staff RBAC, support tier: on a SUPPORT (impersonation) session a
  // staffer without support.edit is READ-ONLY inside the portal — the gate
  // 403s mutating requests and passes everything else straight through.
  return supportWriteGate(req, res, next);
};
