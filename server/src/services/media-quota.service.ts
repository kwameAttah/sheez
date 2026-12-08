import { AggregateField, FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * Per-store media quota — how many images a store may hold and how much
 * storage they may occupy.
 *
 * The LIMIT lives denormalized on `tenants/{id}.mediaQuota` (same trick as
 * `.billing`): the Stores list already batch-reads tenant docs, so showing
 * every store's limit costs no extra reads. Absent map = the defaults below,
 * so no migration and no backfill — a store that never had a quota simply
 * starts on 50 images / 2 GB.
 *
 * USAGE is computed live with ONE aggregate query per store
 * (count + sum of `size`), never stored — a running counter would drift the
 * first time a delete failed halfway, and this collection is small enough
 * that the truth is cheap.
 *
 * Enforcement is on the TENANT upload path only (mediaService.upload). A
 * platform-library assignment copies an image in on staff's behalf during
 * onboarding and deliberately bypasses the check — staff can raise the limit
 * anyway, and half-finishing an onboarding run over a quota would be worse
 * than being slightly over it.
 */

export const DEFAULT_MAX_IMAGES = 50;
export const DEFAULT_MAX_BYTES = 2 * 1024 * 1024 * 1024; // 2 GB

export interface MediaQuota {
  maxImages: number;
  maxBytes: number;
}

export interface MediaUsage {
  images: number;
  bytes: number;
}

function root(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId);
}

/** Read-time defaults; a partial/garbage map still yields sane numbers. */
export function normalizeQuota(raw: unknown): MediaQuota {
  const q = (raw ?? {}) as { maxImages?: unknown; maxBytes?: unknown };
  const maxImages =
    typeof q.maxImages === 'number' && Number.isFinite(q.maxImages) && q.maxImages >= 0
      ? Math.floor(q.maxImages)
      : DEFAULT_MAX_IMAGES;
  const maxBytes =
    typeof q.maxBytes === 'number' && Number.isFinite(q.maxBytes) && q.maxBytes >= 0
      ? Math.floor(q.maxBytes)
      : DEFAULT_MAX_BYTES;
  return { maxImages, maxBytes };
}

function prettyBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(1)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(0)} KB`;
  return `${bytes} B`;
}

export const mediaQuotaService = {
  async getQuota(tenantId: string): Promise<MediaQuota> {
    const snap = await root(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Tenant not found');
    return normalizeQuota((snap.data() as { mediaQuota?: unknown }).mediaQuota);
  },

  /** One aggregate: how many images and how many bytes this store holds. */
  async getUsage(tenantId: string): Promise<MediaUsage> {
    try {
      const agg = await root(tenantId)
        .collection('media')
        .aggregate({ c: AggregateField.count(), total: AggregateField.sum('size') })
        .get();
      const data = agg.data() as { c?: number; total?: number };
      return { images: data.c ?? 0, bytes: Math.max(0, Math.round(data.total ?? 0)) };
    } catch (err) {
      // Never let a usage read break an upload or the Stores list.
      console.warn(`[media-quota] usage aggregate failed for ${tenantId}:`, err);
      return { images: 0, bytes: 0 };
    }
  },

  async getStatus(tenantId: string) {
    const [quota, usage] = await Promise.all([
      this.getQuota(tenantId),
      this.getUsage(tenantId),
    ]);
    return { ...quota, ...usage };
  },

  /**
   * Gate one upload. Both dimensions are checked, and the message says what
   * the store actually has — a bare "quota exceeded" leaves them guessing
   * whether to delete images or ask for more room.
   */
  async assertCanUpload(tenantId: string, incomingBytes: number) {
    const [quota, usage] = await Promise.all([
      this.getQuota(tenantId),
      this.getUsage(tenantId),
    ]);

    if (usage.images >= quota.maxImages) {
      throw new AppError(
        413,
        `Media limit reached: ${usage.images} of ${quota.maxImages} images used. ` +
          'Delete some images, or ask Sheez support to raise the limit.',
      );
    }
    if (usage.bytes + incomingBytes > quota.maxBytes) {
      throw new AppError(
        413,
        `Storage limit reached: ${prettyBytes(usage.bytes)} of ${prettyBytes(quota.maxBytes)} used, ` +
          `and this file is ${prettyBytes(incomingBytes)}. Delete some images, or ask ` +
          'Sheez support to raise the limit.',
      );
    }
  },

  /** Console-only write (SYSTEM_ADMIN). Absent field = leave as-is. */
  async setQuota(tenantId: string, input: { maxImages?: number; maxBytes?: number }) {
    const snap = await root(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Tenant not found');
    const current = normalizeQuota((snap.data() as { mediaQuota?: unknown }).mediaQuota);
    const next: MediaQuota = {
      maxImages: input.maxImages ?? current.maxImages,
      maxBytes: input.maxBytes ?? current.maxBytes,
    };
    await root(tenantId).set(
      { mediaQuota: next, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    return { ...next, ...(await this.getUsage(tenantId)) };
  },
};
