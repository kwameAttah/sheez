import { createHash, randomBytes } from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { AppError } from '../../middleware/errorHandler.js';

/**
 * Platform API keys — hashed bearer credentials for machine-to-machine calls
 * to the platform admin API (`/api/super-admin/*`, accepted by superAuth
 * alongside the legacy portal JWT).
 *
 * Only `sha256(raw)` is stored; the raw key (`fbk_<48 hex>`) is returned ONCE
 * at creation/rotation and can never be recovered. Revocation is a tombstone
 * (`revokedAt`), kept for audit; the console list shows active keys only.
 */

const PREFIX = 'fbk_';

// Top-level platform collection (Admin-SDK only — no client security rule).
function keys() {
  return appDb().collection('platform_api_keys');
}

function sha256Hex(value: string): string {
  return createHash('sha256').update(value).digest('hex');
}

interface ApiKeyDoc {
  name: string;
  hashHex: string;
  prefix: string; // first 8 chars of the raw key — the display fingerprint
  lastFour: string;
  createdAt?: Timestamp;
  createdBy: { uid: string; email: string | null };
  lastUsedAt?: Timestamp | null;
  revokedAt?: Timestamp | null;
  revokedBy?: { uid: string; email: string | null } | null;
}

/** Console-facing shape — never includes hashHex. */
function dto(id: string, d: ApiKeyDoc) {
  return {
    id,
    name: d.name,
    fingerprint: `${d.prefix}…${d.lastFour}`,
    createdAt: d.createdAt?.toDate?.() ?? null,
    createdBy: d.createdBy?.email ?? d.createdBy?.uid ?? null,
    lastUsedAt: d.lastUsedAt?.toDate?.() ?? null,
    revokedAt: d.revokedAt?.toDate?.() ?? null,
  };
}

// lastUsedAt is stamped at most once per key per window (same in-memory
// throttle pattern as activityTracker) so a busy integration doesn't turn
// every request into a Firestore write.
const lastStampMap = new Map<string, number>();
const STAMP_THROTTLE_MS = 5 * 60 * 1000;

export const apiKeyService = {
  /** Create a key. The `raw` in the result is shown once and never stored. */
  async create(name: string, createdBy: { uid: string; email?: string | null }) {
    const raw = PREFIX + randomBytes(24).toString('hex');
    const doc: ApiKeyDoc = {
      name,
      hashHex: sha256Hex(raw),
      prefix: raw.slice(0, PREFIX.length + 4),
      lastFour: raw.slice(-4),
      createdBy: { uid: createdBy.uid, email: createdBy.email ?? null },
      lastUsedAt: null,
      revokedAt: null,
      revokedBy: null,
    };
    const ref = await keys().add({ ...doc, createdAt: FieldValue.serverTimestamp() });
    const saved = (await ref.get()).data() as ApiKeyDoc;
    return { ...dto(ref.id, saved), raw };
  },

  /** Active keys only (revoked ones stay in Firestore for audit). */
  async list() {
    const snap = await keys().where('revokedAt', '==', null).get();
    return snap.docs
      .map((d) => dto(d.id, d.data() as ApiKeyDoc))
      .sort((a, b) => (b.createdAt?.getTime() ?? 0) - (a.createdAt?.getTime() ?? 0));
  },

  /** Idempotent: revoking a revoked key is a no-op. */
  async revoke(id: string, by: { uid: string; email?: string | null }) {
    const ref = keys().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'API key not found');
    const data = doc.data() as ApiKeyDoc;
    if (data.revokedAt) return dto(id, data);
    await ref.set(
      {
        revokedAt: FieldValue.serverTimestamp(),
        revokedBy: { uid: by.uid, email: by.email ?? null },
      },
      { merge: true },
    );
    return dto(id, (await ref.get()).data() as ApiKeyDoc);
  },

  /** Revoke + reissue under the same name. Returns the NEW raw key (once). */
  async rotate(id: string, by: { uid: string; email?: string | null }) {
    const doc = await keys().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'API key not found');
    const data = doc.data() as ApiKeyDoc;
    if (data.revokedAt) throw new AppError(400, 'Key is already revoked — create a new one instead');
    await this.revoke(id, by);
    return this.create(data.name, by);
  },

  /**
   * Verify a presented bearer token. Returns the key's identity or null —
   * never throws for a bad token (the middleware turns null into a 401).
   */
  async verify(raw: string): Promise<{ id: string; name: string } | null> {
    if (!raw.startsWith(PREFIX)) return null;
    const snap = await keys().where('hashHex', '==', sha256Hex(raw)).limit(1).get();
    if (snap.empty) return null;
    const doc = snap.docs[0];
    const data = doc.data() as ApiKeyDoc;
    if (data.revokedAt) return null;

    const now = Date.now();
    if (now - (lastStampMap.get(doc.id) ?? 0) > STAMP_THROTTLE_MS) {
      lastStampMap.set(doc.id, now);
      void doc.ref
        .set({ lastUsedAt: FieldValue.serverTimestamp() }, { merge: true })
        .catch(() => {
          // Non-critical — the stamp is telemetry, not authz.
        });
    }
    return { id: doc.id, name: data.name };
  },
};
