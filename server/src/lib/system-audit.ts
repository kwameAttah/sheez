import type { Request } from 'express';
import { auditService } from '../services/super-admin/audit.service.js';
import { getTenantId, hasTenantContext } from './tenant-context.js';

/**
 * Platform-audit a System Console action straight from the request.
 *
 * Actor = `req.jwtPayload` — the REAL operator identity, which survives the
 * x-acting-tenant override untouched, so a support session still attributes to
 * the operator. Tenant = the ACTIVE tenant context (acting-aware), so a console
 * mutation made "as" another tenant lands against that tenant. Best-effort and
 * never throws (delegates to auditService.logSystemEvent).
 */
export function logSystemEventFromReq(
  req: Request,
  input: {
    category: string;
    action: string;
    tenantId?: string;
    previousValue?: unknown;
    newValue?: unknown;
  },
): void {
  try {
    const forwarded = req.headers['x-forwarded-for'];
    const ip =
      (typeof forwarded === 'string' ? forwarded.split(',')[0].trim() : undefined) ||
      req.ip ||
      undefined;
    const userAgent =
      typeof req.headers['user-agent'] === 'string' ? req.headers['user-agent'] : undefined;

    auditService.logSystemEvent({
      category: input.category,
      action: input.action,
      actorId: req.jwtPayload?.userId,
      actorEmail: req.jwtPayload?.email,
      tenantId: input.tenantId ?? (hasTenantContext() ? getTenantId() : undefined),
      previousValue: input.previousValue,
      newValue: input.newValue,
      ipAddress: ip,
      userAgent,
    });
  } catch (err) {
    console.error('[platform-audit] logSystemEventFromReq failed:', err);
  }
}
