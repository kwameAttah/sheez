import { Request, Response, NextFunction } from 'express';
import { FieldValue } from 'firebase-admin/firestore';
import { UserRole } from '../constants/enums.js';
import { appDb } from '../lib/firestore.js';

// In-memory throttle: tenantId → last DB update timestamp
const lastUpdateMap = new Map<string, number>();
const THROTTLE_MS = 5 * 60 * 1000; // 5 minutes

/**
 * Middleware that tracks tenant last activity.
 * Must run after `authenticate` (which sets req.tenantId).
 * Fire-and-forget update to central DB, throttled to once per 5 min per tenant.
 *
 * `lastActivityAt` answers ONE question for the console: is this shop still
 * trading? Only the shop can answer it, so platform staff are excluded outright
 * — whatever tenant their login happens to be homed on. Mounting order already
 * keeps a support session off the TARGET store (`resolveActingTenant` runs
 * after us); this keeps a console session off the OPERATOR'S OWN home store,
 * which is the leak that made an idle store report itself active every time an
 * operator opened the Stores list. See lib/platform-tenant.ts for why staff
 * were ever homed on a customer store in the first place.
 */
export function trackActivity(req: Request, _res: Response, next: NextFunction) {
  if (req.jwtPayload?.role === UserRole.SYSTEM_ADMIN) return next();

  const tenantId = req.tenantId;
  if (!tenantId) return next();

  const now = Date.now();
  const lastUpdate = lastUpdateMap.get(tenantId) ?? 0;

  if (now - lastUpdate > THROTTLE_MS) {
    lastUpdateMap.set(tenantId, now);
    appDb()
      .collection('tenants')
      .doc(tenantId)
      .set({ lastActivityAt: FieldValue.serverTimestamp() }, { merge: true })
      .catch(() => {
        // Non-critical — silently ignore failures
      });
  }

  next();
}
