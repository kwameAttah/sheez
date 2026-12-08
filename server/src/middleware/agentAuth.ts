import type { NextFunction, Request, Response } from 'express';
import { UserRole } from '../constants/enums.js';
import { AppError } from './errorHandler.js';
import { agentKeyService } from '../services/agent-key.service.js';
import { auditService } from '../services/super-admin/audit.service.js';

/**
 * BYA ("bring your AI agent") authentication — the agent counterpart of
 * `authenticate`, dispatched in routes/index.ts whenever the bearer token
 * carries the fba_ prefix.
 *
 * The contract:
 *  - the key is tenant-BOUND: tenant context is forced from the key and
 *    x-acting-tenant is ignored (resolveActingTenant never runs on the agent
 *    chain);
 *  - the principal is synthetic (`agent:<keyId>`, role ADMIN) so downstream
 *    requirePermission/requireAdmin guards and auditTrail attribution work
 *    unchanged — but authorization does NOT come from the role: the explicit
 *    method+path ALLOWLIST below is the only real gate (hasPermission passes
 *    unconditionally for ADMIN, and the role must never be SYSTEM_ADMIN, which
 *    would open /system and the subscription-guard exemption);
 *  - PUT /settings additionally whitelists BODY KEYS, so an agent can polish
 *    the store identity and receipt but can never flip payment methods or
 *    module toggles;
 *  - every request is rate-limited per key, and every mutating success is
 *    platform-audited as AGENT (per-tenant audit_logs rows come free via
 *    auditTrail, attributed to `agent:<keyId>` through req.user).
 */

export const AGENT_RATE_LIMIT_PER_MINUTE = 120;

// Matched against req.path INSIDE the /api router (e.g. '/products/abc').
// KEEP IN SYNC with the endpoint docs served by GET /api/agent/manifest.
const ALLOWLIST: ReadonlyArray<{ methods: readonly string[]; pattern: RegExp }> = [
  { methods: ['GET'], pattern: /^\/agent\/manifest\/?$/ },
  { methods: ['GET'], pattern: /^\/setup-status\/?$/ },
  { methods: ['GET', 'POST'], pattern: /^\/categories\/?$/ },
  { methods: ['GET', 'PUT', 'DELETE'], pattern: /^\/categories\/[^/]+$/ },
  { methods: ['GET', 'POST'], pattern: /^\/products\/?$/ },
  { methods: ['GET'], pattern: /^\/products\/(generate-sku|low-stock)$/ },
  { methods: ['POST'], pattern: /^\/products\/bulk-import$/ },
  { methods: ['GET', 'PUT', 'DELETE'], pattern: /^\/products\/[^/]+$/ },
  { methods: ['GET'], pattern: /^\/media\/?$/ },
  { methods: ['GET'], pattern: /^\/media\/folders$/ },
  { methods: ['POST'], pattern: /^\/media\/upload$/ },
  { methods: ['GET', 'DELETE'], pattern: /^\/media\/[^/]+$/ },
  { methods: ['GET', 'PUT'], pattern: /^\/settings\/?$/ },
  { methods: ['POST'], pattern: /^\/settings\/logo$/ },
  { methods: ['GET'], pattern: /^\/customers\/?$/ },
  { methods: ['POST'], pattern: /^\/customers\/import\/commit$/ },
];

/** PUT /settings body keys an agent may send — identity + receipt polish only. */
export const AGENT_SETTINGS_KEYS: ReadonlySet<string> = new Set([
  'name',
  'address',
  'phone',
  'email',
  'receiptHeader',
  'receiptFooter',
  'taxRate',
  'taxEnabled',
]);

export function isAgentToken(req: Request): boolean {
  const h = req.headers.authorization;
  return typeof h === 'string' && h.startsWith('Bearer fba_');
}

/** Exported for the emulator pin test — the gate itself, free of Express. */
export function isPathAllowedForAgent(method: string, path: string): boolean {
  return ALLOWLIST.some((e) => e.methods.includes(method) && e.pattern.test(path));
}

// Requests-per-minute per key — fixed window, same in-memory Map pattern as
// activityTracker (no rate-limit infra exists in this server; this is the
// first). Shared with the MCP endpoint so REST + MCP draw from ONE budget.
const windows = new Map<string, { windowStart: number; count: number }>();

export function agentRateLimitExceeded(keyId: string, nowMs = Date.now()): boolean {
  const w = windows.get(keyId);
  if (!w || nowMs - w.windowStart >= 60_000) {
    windows.set(keyId, { windowStart: nowMs, count: 1 });
    return false;
  }
  w.count += 1;
  return w.count > AGENT_RATE_LIMIT_PER_MINUTE;
}

export const agentAuthenticate = async (req: Request, res: Response, next: NextFunction) => {
  try {
    const raw = (req.headers.authorization ?? '').slice('Bearer '.length).trim();
    const { key, reason } = await agentKeyService.verify(raw);
    if (!key) {
      throw new AppError(
        401,
        reason === 'expired'
          ? 'This agent key has expired. Ask platform staff to mint a fresh one from the store record.'
          : 'Invalid or revoked agent key',
      );
    }

    if (agentRateLimitExceeded(key.id)) {
      throw new AppError(
        429,
        `Agent rate limit exceeded (${AGENT_RATE_LIMIT_PER_MINUTE} requests/minute). Slow down and retry.`,
      );
    }

    if (!isPathAllowedForAgent(req.method, req.path)) {
      throw new AppError(403, `${req.method} ${req.path} is not available to onboarding agents`);
    }

    if (
      req.method === 'PUT' &&
      /^\/settings\/?$/.test(req.path) &&
      req.body &&
      typeof req.body === 'object'
    ) {
      const offending = Object.keys(req.body).filter((k) => !AGENT_SETTINGS_KEYS.has(k));
      if (offending.length) {
        throw new AppError(
          403,
          `Settings keys not available to onboarding agents: ${offending.join(', ')}`,
        );
      }
    }

    req.isAgentRequest = true;
    req.agentKey = { id: key.id, name: key.name, tenantId: key.tenantId };
    // Tenant context comes from the KEY. No resolveActingTenant on this chain,
    // so an x-acting-tenant header (even a forged one) is inert.
    req.tenantId = key.tenantId;
    req.tenantSlug = key.tenantSlug;
    req.user = {
      id: `agent:${key.id}`,
      email: 'agent@sheez.local',
      name: `AI agent (${key.name})`,
      role: UserRole.ADMIN,
      branchIds: [],
      allBranches: true,
    };

    // Platform-audit mutating successes. Fire-and-forget on finish; the
    // per-tenant audit_logs row is written by auditTrail like any admin write.
    if (req.method !== 'GET') {
      res.on('finish', () => {
        if (res.statusCode >= 400) return;
        auditService.logSystemEvent({
          category: 'AGENT',
          action: `${req.method} ${req.path}`,
          actorId: `agent:${key.id}`,
          tenantId: key.tenantId,
          newValue: { keyName: key.name, status: res.statusCode },
        });
      });
    }

    next();
  } catch (error) {
    next(error);
  }
};
