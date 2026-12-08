import { createHash, randomBytes } from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * Agent keys — tenant-scoped, EXPIRING bearer credentials for BYA ("bring your
 * AI agent") store onboarding. A key lets an AI agent (Claude Code or any
 * HTTP-capable harness) act on exactly ONE store through the allowlisted
 * surface in middleware/agentAuth.ts — nothing else, nowhere else.
 *
 * Deliberately a separate collection from platform_api_keys: those are
 * platform-wide, non-expiring credentials for the retired portal surface
 * (superAuth queries that collection); agent keys are per-tenant and expiring,
 * and are accepted only by the tenant API's agent chain. Only sha256(raw) is
 * stored; the raw key (`fba_<48 hex>`) is returned ONCE at mint and can never
 * be recovered. Revocation is a tombstone (`revokedAt`), kept for audit.
 */

const PREFIX = 'fba_';
export const AGENT_KEY_DEFAULT_TTL_HOURS = 72;
export const AGENT_KEY_MAX_TTL_HOURS = 168; // 7 days — long enough for a slow onboarding, short enough to not be a standing credential

// Top-level platform collection (Admin-SDK only — no client security rule).
function keys() {
  return appDb().collection('platform_agent_keys');
}

function sha256Hex(value: string): string {
  return createHash('sha256').update(value).digest('hex');
}

interface AgentKeyDoc {
  name: string;
  hashHex: string;
  prefix: string; // first 8 chars of the raw key — the display fingerprint
  lastFour: string;
  tenantId: string;
  tenantSlug: string;
  expiresAt: Timestamp;
  createdAt?: Timestamp;
  createdBy: { uid: string; email: string | null };
  lastUsedAt?: Timestamp | null;
  revokedAt?: Timestamp | null;
  revokedBy?: { uid: string; email: string | null } | null;
}

/** Console-facing shape — never includes hashHex. */
function dto(id: string, d: AgentKeyDoc) {
  const expiresAt = d.expiresAt?.toDate?.() ?? null;
  return {
    id,
    name: d.name,
    tenantId: d.tenantId,
    fingerprint: `${d.prefix}…${d.lastFour}`,
    expiresAt,
    expired: expiresAt ? expiresAt.getTime() <= Date.now() : false,
    createdAt: d.createdAt?.toDate?.() ?? null,
    createdBy: d.createdBy?.email ?? d.createdBy?.uid ?? null,
    lastUsedAt: d.lastUsedAt?.toDate?.() ?? null,
    revokedAt: d.revokedAt?.toDate?.() ?? null,
  };
}

// Nullable-key shape rather than a discriminated union: the repo compiles with
// strictNullChecks off, where boolean-discriminant narrowing doesn't apply.
export interface AgentKeyVerification {
  key: { id: string; name: string; tenantId: string; tenantSlug: string; expiresAt: Date } | null;
  /** Set when key is null. 'expired' earns a distinct 401 (ask for a fresh key). */
  reason?: 'invalid' | 'expired';
}

// lastUsedAt is stamped at most once per key per window (same in-memory
// throttle pattern as activityTracker / api-key.service).
const lastStampMap = new Map<string, number>();
const STAMP_THROTTLE_MS = 5 * 60 * 1000;

export const agentKeyService = {
  /** Mint a key for one store. The `raw` in the result is shown once, never stored. */
  async create(
    tenantId: string,
    name: string,
    ttlHours: number | undefined,
    createdBy: { uid: string; email?: string | null },
  ) {
    const tenantSnap = await appDb().collection('tenants').doc(tenantId).get();
    if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');
    const tenant = tenantSnap.data() as { slug?: string; status?: string };
    // A PENDING_SETUP store 503s every agent request (resolveTenant) and a
    // suspended one must not be writable at all — refuse up front with a
    // message that says what to do instead.
    if (tenant.status !== 'TRIAL' && tenant.status !== 'ACTIVE') {
      throw new AppError(
        409,
        `Agent keys can only be minted for TRIAL or ACTIVE stores (this one is ${tenant.status ?? 'unknown'})`,
      );
    }

    const ttl = Math.min(
      Math.max(Math.floor(ttlHours ?? AGENT_KEY_DEFAULT_TTL_HOURS), 1),
      AGENT_KEY_MAX_TTL_HOURS,
    );
    const raw = PREFIX + randomBytes(24).toString('hex');
    const doc: AgentKeyDoc = {
      name,
      hashHex: sha256Hex(raw),
      prefix: raw.slice(0, PREFIX.length + 4),
      lastFour: raw.slice(-4),
      tenantId,
      tenantSlug: tenant.slug ?? '',
      expiresAt: Timestamp.fromDate(new Date(Date.now() + ttl * 3_600_000)),
      createdBy: { uid: createdBy.uid, email: createdBy.email ?? null },
      lastUsedAt: null,
      revokedAt: null,
      revokedBy: null,
    };
    const ref = await keys().add({ ...doc, createdAt: FieldValue.serverTimestamp() });
    const saved = (await ref.get()).data() as AgentKeyDoc;
    return { ...dto(ref.id, saved), raw };
  },

  /** All non-revoked keys for one store, newest first (expired ones flagged). */
  async listForTenant(tenantId: string) {
    const snap = await keys().where('tenantId', '==', tenantId).get();
    return snap.docs
      .map((d) => ({ id: d.id, data: d.data() as AgentKeyDoc }))
      .filter((r) => !r.data.revokedAt)
      .map((r) => dto(r.id, r.data))
      .sort((a, b) => (b.createdAt?.getTime() ?? 0) - (a.createdAt?.getTime() ?? 0));
  },

  /** Idempotent tombstone. */
  async revoke(id: string, by: { uid: string; email?: string | null }) {
    const ref = keys().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Agent key not found');
    const data = doc.data() as AgentKeyDoc;
    if (data.revokedAt) return dto(id, data);
    await ref.set(
      {
        revokedAt: FieldValue.serverTimestamp(),
        revokedBy: { uid: by.uid, email: by.email ?? null },
      },
      { merge: true },
    );
    return dto(id, (await ref.get()).data() as AgentKeyDoc);
  },

  /**
   * Verify a presented bearer token. Never throws for a bad token — the
   * middleware turns the verdict into 401s (with a distinct message for
   * expiry, so an agent knows to ask staff for a fresh key).
   */
  async verify(raw: string): Promise<AgentKeyVerification> {
    if (!raw.startsWith(PREFIX)) return { key: null, reason: 'invalid' };
    const snap = await keys().where('hashHex', '==', sha256Hex(raw)).limit(1).get();
    if (snap.empty) return { key: null, reason: 'invalid' };
    const doc = snap.docs[0];
    const data = doc.data() as AgentKeyDoc;
    if (data.revokedAt) return { key: null, reason: 'invalid' };
    const expiresAt = data.expiresAt?.toDate?.();
    if (!expiresAt || expiresAt.getTime() <= Date.now()) return { key: null, reason: 'expired' };

    const now = Date.now();
    if (now - (lastStampMap.get(doc.id) ?? 0) > STAMP_THROTTLE_MS) {
      lastStampMap.set(doc.id, now);
      void doc.ref
        .set({ lastUsedAt: FieldValue.serverTimestamp() }, { merge: true })
        .catch(() => {
          // Non-critical — the stamp is telemetry, not authz.
        });
    }
    return {
      key: {
        id: doc.id,
        name: data.name,
        tenantId: data.tenantId,
        tenantSlug: data.tenantSlug,
        expiresAt,
      },
    };
  },
};
