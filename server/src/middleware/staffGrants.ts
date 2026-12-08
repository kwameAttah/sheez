import type { NextFunction, Request, Response } from 'express';
import { UserRole } from '../constants/enums.js';
import { AppError } from './errorHandler.js';
import {
  platformStaffService,
  type StaffAction,
  type StaffSection,
} from '../services/platform-staff.service.js';
import { supportSessionService } from '../services/support-session.service.js';

/**
 * Atomic RBAC for platform staff, enforced mechanically:
 *   HTTP method → action   (GET/HEAD=read, POST/PUT/PATCH=edit, DELETE=delete)
 *   path        → section  (ordered SECTION_ROUTES below, first match wins)
 *
 * `staffGrantsGate` mounts on the whole /api/system router (right after its
 * requireRole(SYSTEM_ADMIN)), so every current — and future — console
 * endpoint is covered without per-route wiring. `requireStaffGrant(section)`
 * covers the few SYSTEM_ADMIN-gated routes that live OUTSIDE /system (payout
 * config, payment keys, custom domain, feature-flag manage, branches,
 * sms-config); it no-ops for tenant users, whose own permission system
 * already governs them.
 *
 * Fail-open rules (deliberate, mirrors the billing rollout):
 *  - no platform_staff doc → legacy superuser, full access;
 *  - path not in SECTION_ROUTES → allowed (update the catalog when adding
 *    features — see the checklist in platform-staff.service.ts).
 * `isActive: false` is the one hard gate that always wins.
 */

const ACTION_BY_METHOD: Record<string, StaffAction> = {
  GET: 'read',
  HEAD: 'read',
  POST: 'edit',
  PUT: 'edit',
  PATCH: 'edit',
  DELETE: 'delete',
};

// Ordered — tenant-subresource routes before the generic /tenants catch-all.
const SECTION_ROUTES: ReadonlyArray<{ pattern: RegExp; section: StaffSection }> = [
  { pattern: /^\/tenants\/[^/]+\/products\/[^/]+\/image$/, section: 'media' },
  // Publishing a store to the Asetena marketplace is its own decision, not part
  // of managing the store record — so it is its own grant.
  { pattern: /^\/tenants\/[^/]+\/marketplace(\/|$)/, section: 'marketplace' },
  // A store's media quota is part of its record, not the platform library.
  { pattern: /^\/tenants\/[^/]+\/media-quota$/, section: 'stores' },
  { pattern: /^\/tenants\/[^/]+\/devices(\/|$)/, section: 'devices' },
  { pattern: /^\/tenants\/[^/]+\/agent-keys(\/|$)/, section: 'stores' },
  { pattern: /^\/agent-keys\//, section: 'stores' },
  { pattern: /^\/tenants(\/|$)/, section: 'stores' },
  { pattern: /^\/stats$/, section: 'stores' },
  { pattern: /^\/leads(\/|$)/, section: 'leads' },
  // The application form belongs to whoever works the leads.
  { pattern: /^\/lead-form(\/|$)/, section: 'leads' },
  { pattern: /^\/support(\/|$)/, section: 'support' },
  { pattern: /^\/audit(\/|$)/, section: 'audit' },
  { pattern: /^\/api-keys(\/|$)/, section: 'providers' },
  {
    pattern: /^\/(email-config|sms-gateway|paystack-gateway|ai-config|message-costs|wallet-mode)(\/|$)/,
    section: 'providers',
  },
  { pattern: /^\/whatsapp-gateway(\/|$)/, section: 'whatsapp' },
  { pattern: /^\/receipt-config(\/|$)/, section: 'receipt' },
  { pattern: /^\/(image-library|image-library-config)(\/|$)/, section: 'media' },
  { pattern: /^\/subscription(\/|$)/, section: 'subscription' },
  { pattern: /^\/sms-wallet(\/|$)/, section: 'sms_wallet' },
  { pattern: /^\/devices(\/|$)/, section: 'devices' },
  { pattern: /^\/marketplace(\/|$)/, section: 'marketplace' },
  { pattern: /^\/staff(\/|$)/, section: 'staff' },
];

/** Exported for the pin test — the mapping itself, free of Express. */
export function sectionForSystemPath(path: string): StaffSection | null {
  for (const entry of SECTION_ROUTES) {
    if (entry.pattern.test(path)) return entry.section;
  }
  return null;
}

function deniedMessage(section: StaffSection, action: StaffAction): string {
  return (
    `You don't have ${action} access to ${section.replace(/_/g, ' ')}. ` +
    'Ask a staff admin to update your grants (Console → Staff).'
  );
}

/** The /api/system gate. Mount immediately after requireRole(SYSTEM_ADMIN). */
export const staffGrantsGate = async (req: Request, _res: Response, next: NextFunction) => {
  try {
    const uid = req.jwtPayload?.userId;
    if (!uid) throw new AppError(401, 'Authentication required');
    const access = await platformStaffService.getAccess(uid);
    if (!access.isActive) {
      throw new AppError(403, 'Your staff account has been deactivated.');
    }
    if (access.superuser) return next();
    // Everyone active may read their own access — the app shell renders the
    // sidebar from it.
    if (req.path === '/staff/me') return next();

    // Support sessions are TWO-TIER. stop/status never trap an operator.
    // Starting a CONSOLE pick is plumbing for pages that carry their own
    // section grants (no support grant needed); starting a full SUPPORT
    // (impersonation) session needs support.READ — and writing INSIDE the
    // portal additionally needs support.EDIT (supportWriteGate below).
    if (req.path === '/support/stop' || req.path === '/support/status') {
      sessionModeCache.delete(uid);
      return next();
    }
    if (req.path === '/support/start') {
      sessionModeCache.delete(uid);
      const mode = (req.body as { mode?: string } | undefined)?.mode;
      if (mode === 'SUPPORT' && !platformStaffService.allowed(access, 'support', 'read')) {
        throw new AppError(403, deniedMessage('support', 'read'));
      }
      return next();
    }

    const section = sectionForSystemPath(req.path);
    if (!section) return next(); // not yet in the catalog — fail open
    const action = ACTION_BY_METHOD[req.method] ?? 'edit';
    if (!platformStaffService.allowed(access, section, action)) {
      throw new AppError(403, deniedMessage(section, action));
    }
    next();
  } catch (err) {
    next(err);
  }
};

const MUTATING_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

// Mode of the operator's ACTIVE acting session, cached briefly so the gate
// costs one doc read per operator per window, not per request. Busted on
// /support/start|stop in staffGrantsGate so a fresh session applies at once.
const sessionModeCache = new Map<string, { at: number; mode: string | null }>();
const SESSION_MODE_CACHE_MS = 30_000;

async function activeSessionMode(uid: string): Promise<string | null> {
  const hit = sessionModeCache.get(uid);
  if (hit && Date.now() - hit.at < SESSION_MODE_CACHE_MS) return hit.mode;
  let mode: string | null = null;
  try {
    const session = await supportSessionService.status(uid);
    mode = (session as { mode?: string } | null)?.mode ?? null;
  } catch {
    mode = null; // fail open — the role gates and audit trail still stand
  }
  sessionModeCache.set(uid, { at: Date.now(), mode });
  return mode;
}

/**
 * READ-ONLY SUPPORT SESSIONS. While impersonating a store (session mode
 * SUPPORT), staff whose `support` grant lacks `edit` can look but not touch:
 * every mutating tenant-portal request 403s. Deliberately narrow — CONSOLE
 * acting passes through (those pages carry their own section grants), /system
 * has staffGrantsGate, and /auth must always work (logout/change-password).
 * Invoked from resolveActingTenant, so it runs exactly and only on acting
 * requests; legacy/superuser operators and support.edit holders pass.
 */
export const supportWriteGate = async (req: Request, res: Response, next: NextFunction) => {
  try {
    if (!MUTATING_METHODS.has(req.method)) return next();
    const p = req.path; // inside the /api router, e.g. '/products/x'
    if (p.startsWith('/system') || p.startsWith('/auth')) return next();
    const uid = req.jwtPayload!.userId;
    const access = await platformStaffService.getAccess(uid);
    if (!access.isActive) {
      throw new AppError(403, 'Your staff account has been deactivated.');
    }
    if (access.superuser || access.grants['support']?.edit === true) return next();
    if ((await activeSessionMode(uid)) !== 'SUPPORT') return next();
    throw new AppError(
      403,
      'Read-only support session — your support grant does not include edit. ' +
        'Ask a staff admin for support edit access to make changes for stores.',
    );
  } catch (err) {
    next(err);
  }
};

/**
 * Grant check for SYSTEM_ADMIN-gated routes OUTSIDE /system. No-op for
 * tenant users. Action defaults to the request method's mapping.
 */
export const requireStaffGrant =
  (section: StaffSection, action?: StaffAction) =>
  async (req: Request, _res: Response, next: NextFunction) => {
    try {
      if (req.user?.role !== UserRole.SYSTEM_ADMIN) return next();
      const uid = req.jwtPayload?.userId;
      if (!uid) throw new AppError(401, 'Authentication required');
      const access = await platformStaffService.getAccess(uid);
      if (!access.isActive) {
        throw new AppError(403, 'Your staff account has been deactivated.');
      }
      if (access.superuser) return next();
      const act = action ?? ACTION_BY_METHOD[req.method] ?? 'edit';
      if (!platformStaffService.allowed(access, section, act)) {
        throw new AppError(403, deniedMessage(section, act));
      }
      next();
    } catch (err) {
      next(err);
    }
  };
