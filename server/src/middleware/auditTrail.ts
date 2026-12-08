import type { Request, Response, NextFunction } from 'express';
import { getTenantRoot } from '../lib/tenant-context.js';
import { auditService } from '../services/audit.service.js';

const MUTATING = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

/** Paths we don't want to audit as "actions" (handled elsewhere or noise). */
function skip(path: string): boolean {
  return (
    path.startsWith('/audit') || // page-view events log themselves
    path.startsWith('/auth') || // login captured explicitly in /auth/touch
    path.startsWith('/bootstrap')
  );
}

/** Turn a request into a coarse {category, action, entityId} for the audit row.
 *  e.g. `POST /api/sales/123/void` → SALES / VOID / 123. */
function describe(req: Request): {
  category: string;
  action: string;
  entityId: string | null;
} {
  const parts = req.originalUrl
    .split('?')[0]
    .split('/')
    .filter(Boolean)
    .filter((p) => p !== 'api');
  const category = (parts[0] ?? 'unknown').toUpperCase();
  const entityId = parts[1] ?? null;
  const suffix = parts[2]; // e.g. void, close, restore, archive
  let action: string;
  if (suffix) {
    action = suffix.toUpperCase();
  } else if (req.method === 'POST') {
    action = 'CREATE';
  } else if (req.method === 'DELETE') {
    action = 'DELETE';
  } else {
    action = 'UPDATE';
  }
  return { category, action, entityId };
}

/**
 * Records every successful mutating request to the per-tenant `audit_logs`
 * collection. Mounted after `verifyUser`, so `req.user` + tenant context are
 * set. The tenant root is captured synchronously (inside the request's
 * async-context); the write fires on `finish` using that captured ref.
 */
export function auditTrail(req: Request, res: Response, next: NextFunction): void {
  if (!MUTATING.has(req.method) || skip(req.path)) {
    next();
    return;
  }

  let root: FirebaseFirestore.DocumentReference | undefined;
  try {
    root = getTenantRoot();
  } catch {
    root = undefined;
  }
  const user = req.user;
  const forwarded = req.headers['x-forwarded-for'];
  const ip =
    (typeof forwarded === 'string' ? forwarded.split(',')[0].trim() : undefined) ||
    req.ip ||
    null;

  res.on('finish', () => {
    if (res.statusCode >= 400 || !root || !user) return;
    const { category, action, entityId } = describe(req);
    void auditService.log(
      {
        userId: user.id,
        userName: user.name,
        action,
        category,
        entityId,
        ipAddress: ip,
        details: { method: req.method, path: req.originalUrl, status: res.statusCode },
      },
      root
    );
  });

  next();
}
