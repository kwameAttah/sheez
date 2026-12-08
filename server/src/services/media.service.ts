import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { getTenantId, getTenantRoot, getTenantSlug } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { mediaQuotaService } from './media-quota.service.js';

interface UploadOptions {
  folder?: string;
  alt?: string;
}

interface ListFilters {
  folder?: string;
  search?: string;
  page?: number;
  limit?: number;
}

interface MediaDoc {
  filename: string; // GCS object path
  originalName: string;
  originalNameLower: string;
  url: string;
  mimeType: string;
  size: number;
  alt: string | null;
  altLower: string | null;
  folder: string;
  uploadedById: string;
  uploadedByName: string | null;
  createdAt: Timestamp;
}

const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';

// Lazy init so importing this module doesn't blow up when GCS creds are absent
// (e.g. in unit-test contexts).
let _storage: Storage | null = null;
function storage() {
  if (!_storage) _storage = new Storage();
  return _storage;
}

function media() {
  return getTenantRoot().collection('media');
}

function users() {
  return getTenantRoot().collection('users');
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return { id: doc.id, name: (doc.data() as { name: string }).name };
}

function toDto(
  id: string,
  data: MediaDoc,
  uploadedBy: { id: string; name: string } | null
) {
  return {
    id,
    filename: data.filename,
    originalName: data.originalName,
    url: data.url,
    mimeType: data.mimeType,
    size: data.size,
    alt: data.alt,
    folder: data.folder,
    uploadedById: data.uploadedById,
    uploadedBy,
    createdAt: data.createdAt.toDate(),
  };
}

/// Collections that denormalize a media image/logo URL in a top-level field.
/// When that media is deleted these must be nulled out, or products, gift
/// packages, and branch logos keep pointing at a now-deleted (broken/cached)
/// image. Historical snapshots (sale items, cart, delivery-order items, the
/// read-time menu builder) are deliberately NOT touched — those are records of
/// what was shown at the time, not live references.
const IMAGE_REF_LOCATIONS: ReadonlyArray<{ collection: string; field: string }> =
  [
    { collection: 'products', field: 'image' },
    { collection: 'gift_packages', field: 'image' },
    { collection: 'branches', field: 'logo' },
  ];

/// Clear every live reference to [url] across the tenant so nothing keeps
/// displaying a deleted image. Best-effort per location: a failure is logged but
/// never blocks the media deletion itself.
async function clearImageReferences(url: string): Promise<void> {
  if (!url) return;
  const root = getTenantRoot();

  // Collections queried by equality on the URL field, then nulled in batches
  // (Firestore caps a WriteBatch at 500 writes).
  for (const { collection, field } of IMAGE_REF_LOCATIONS) {
    try {
      const snap = await root.collection(collection).where(field, '==', url).get();
      for (let i = 0; i < snap.docs.length; i += 400) {
        const batch = root.firestore.batch();
        for (const d of snap.docs.slice(i, i + 400)) {
          batch.update(d.ref, {
            [field]: null,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      }
    } catch (err) {
      console.error(
        `Media cascade: failed clearing ${collection}.${field}:`,
        err instanceof Error ? err.message : 'unknown'
      );
    }
  }

  // settings/store is a single doc holding both the store logo and the
  // storefront/pre-order background image.
  try {
    const sRef = getTenantRoot().collection('settings').doc('store');
    const snap = await sRef.get();
    if (snap.exists) {
      const d = snap.data() as Record<string, unknown>;
      const patch: Record<string, unknown> = {};
      if (d.logo === url) patch.logo = null;
      if (d.storefrontBackgroundUrl === url) patch.storefrontBackgroundUrl = null;
      if (Object.keys(patch).length > 0) {
        patch.updatedAt = FieldValue.serverTimestamp();
        await sRef.update(patch);
      }
    }
  } catch (err) {
    console.error(
      'Media cascade: failed clearing settings/store logo/background:',
      err instanceof Error ? err.message : 'unknown'
    );
  }
}

/// Every place a picture can be shown, as reported by `mediaService.usage`.
/// The first five are cleared by the delete cascade above; SHOWCASE_BANNER and
/// MENU_TILE are not (they live inside storefront settings docs), so after a
/// delete they point at a file that no longer exists. Either way the picture
/// disappears from that place, which is what the delete confirm has to say.
export type MediaUsageKind =
  | 'PRODUCT'
  | 'GIFT_PACKAGE'
  | 'BRANCH_LOGO'
  | 'STORE_LOGO'
  | 'STOREFRONT_BACKGROUND'
  | 'SHOWCASE_BANNER'
  | 'MENU_TILE';

export interface MediaUsagePlace {
  kind: MediaUsageKind;
  /** Doc id for PRODUCT / GIFT_PACKAGE / BRANCH_LOGO / MENU_TILE, else null. */
  id: string | null;
  name: string;
}

const REF_KIND: Record<string, MediaUsageKind> = {
  products: 'PRODUCT',
  gift_packages: 'GIFT_PACKAGE',
  branches: 'BRANCH_LOGO',
};

const KIND_ORDER: MediaUsageKind[] = [
  'STORE_LOGO',
  'STOREFRONT_BACKGROUND',
  'SHOWCASE_BANNER',
  'MENU_TILE',
  'PRODUCT',
  'GIFT_PACKAGE',
  'BRANCH_LOGO',
];

/** Most pictures one usage call may ask about (the client chunks above it). */
export const MEDIA_USAGE_MAX_IDS = 100;

/// Firestore caps an `in` filter at 30 values.
const IN_CHUNK = 30;

function nameOf(v: unknown): string {
  return typeof v === 'string' && v.trim() ? v.trim() : 'Untitled';
}

/** Turn a filename into something safe to sit in an object path. */
function safeObjectName(originalName: string) {
  return originalName.replace(/[^a-zA-Z0-9._-]/g, '_');
}

/**
 * Write bytes to the media bucket at [objectPath] and return the public URL.
 *
 * Storage only — it creates NO tenant media doc, so callers outside the tenant
 * media library (platform-owned artifacts like device-assignment evidence) can
 * store a file that never appears in, and can never be deleted from, a store's
 * own Media page.
 */
export async function uploadPublicObject(
  file: { buffer: Buffer; mimetype: string },
  objectPath: string,
): Promise<string> {
  const bucket = storage().bucket(BUCKET);
  const gcsFile = bucket.file(objectPath);

  try {
    await gcsFile.save(file.buffer, {
      contentType: file.mimetype,
      resumable: false,
      metadata: { cacheControl: 'public, max-age=31536000' },
    });
    // Make publicly readable. The bucket likely has uniform bucket-level
    // access; if so this no-ops and we rely on public IAM. Wrapped to avoid
    // crashing the upload on permission errors — the URL still resolves
    // for buckets configured public.
    try {
      await gcsFile.makePublic();
    } catch {
      // ignore — uniform bucket-level access doesn't allow per-object ACLs
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : 'unknown error';
    throw new AppError(500, `Storage upload failed: ${msg}`);
  }

  return `https://storage.googleapis.com/${BUCKET}/${encodeURIComponent(objectPath)}`;
}

/**
 * Delete one object by its storage path. Used by callers that own a blob
 * WITHOUT a `media` doc (platform-owned paths such as lead attachments), where
 * `mediaService.delete` has nothing to look up.
 *
 * `ignoreNotFound` so removing the same thing twice is not an error — the
 * caller's row is the source of truth, and an already-gone object is the
 * desired end state either way.
 */
export async function deleteObject(objectPath: string): Promise<void> {
  await storage().bucket(BUCKET).file(objectPath).delete({ ignoreNotFound: true });
}

export const mediaService = {
  async upload(file: Express.Multer.File, userId: string, options: UploadOptions = {}) {
    const { folder = '', alt } = options;
    let tenantSlug: string;
    try {
      tenantSlug = getTenantSlug();
    } catch {
      throw new AppError(500, 'Tenant context unavailable for media upload');
    }

    // Quota gate BEFORE the object is written, so a refused upload leaves
    // nothing orphaned in the bucket.
    await mediaQuotaService.assertCanUpload(getTenantId(), file.size ?? 0);

    const timestamp = Date.now();
    const safeName = safeObjectName(file.originalname);
    const objectPath = folder
      ? `${tenantSlug}/${folder}/${timestamp}-${safeName}`
      : `${tenantSlug}/${timestamp}-${safeName}`;

    const url = await uploadPublicObject(file, objectPath);

    const ref = media().doc();
    const userInfo = await userSnapshot(userId);
    await ref.set({
      filename: objectPath,
      originalName: file.originalname,
      originalNameLower: file.originalname.toLowerCase(),
      url,
      mimeType: file.mimetype,
      size: file.size,
      alt: alt || null,
      altLower: alt ? alt.toLowerCase() : null,
      folder,
      uploadedById: userId,
      uploadedByName: userInfo?.name ?? null,
      createdAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as MediaDoc, userInfo);
  },

  async list(filters: ListFilters = {}) {
    const { folder, search, page = 1, limit = 24 } = filters;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = media();
    if (folder !== undefined && folder !== '') q = q.where('folder', '==', folder);

    if (search) {
      // Prefix-match on originalNameLower OR altLower; merge results.
      const lower = search.toLowerCase();
      const end = lower + '';
      const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
      const [byName, byAlt] = await Promise.all([
        media()
          .where('originalNameLower', '>=', lower)
          .where('originalNameLower', '<=', end)
          .limit(limit * 4)
          .get(),
        media()
          .where('altLower', '>=', lower)
          .where('altLower', '<=', end)
          .limit(limit * 4)
          .get(),
      ]);
      [...byName.docs, ...byAlt.docs].forEach((d) => merged.set(d.id, d));
      let rows = Array.from(merged.values()).map((d) => ({ id: d.id, data: d.data() as MediaDoc }));
      if (folder !== undefined && folder !== '') {
        rows = rows.filter((r) => r.data.folder === folder);
      }
      rows.sort((a, b) => b.data.createdAt.toMillis() - a.data.createdAt.toMillis());
      const total = rows.length;
      const paged = rows.slice(skip, skip + limit);
      const enriched = await Promise.all(
        paged.map(async (r) => toDto(r.id, r.data, await userSnapshot(r.data.uploadedById)))
      );
      return {
        data: enriched,
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    }

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();
    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as MediaDoc;
        const user = await userSnapshot(data.uploadedById);
        return toDto(d.id, data, user);
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await media().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Media not found');
    const data = doc.data() as MediaDoc;
    return toDto(doc.id, data, await userSnapshot(data.uploadedById));
  },

  async delete(id: string) {
    const ref = media().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Media not found');
    const data = doc.data() as MediaDoc;

    // Clear every live reference to this image (products, gift packages, branch
    // logos, store logo/background) before removing the file, so nothing keeps
    // pointing at a deleted image on the POS or the public storefront.
    await clearImageReferences(data.url);

    try {
      await storage().bucket(BUCKET).file(data.filename).delete({ ignoreNotFound: true });
    } catch (err) {
      console.error(
        'Cloud Storage delete error:',
        err instanceof Error ? err.message : 'unknown'
      );
    }

    await ref.delete();
    return { message: 'Media deleted' };
  },

  /**
   * Where each picture is shown, keyed by media id, so the delete confirm can
   * say what a delete will take the picture off BEFORE it happens. Deleting a
   * picture clears it from every product using it (see clearImageReferences),
   * and on 2026-11-14 a shop tidying its Media page stripped the photos off 49
   * products without knowing.
   *
   * Matching is the SAME exact-URL equality the cascade uses, so what this
   * reports is what a delete would clear (pinned by test-media-cascade-delete).
   * A missing id answers []: it is already gone. Unlike the cascade this is
   * not best-effort: a failed lookup must surface as an error the client can
   * show ("couldn't check"), never as a confident "not used anywhere".
   */
  async usage(ids: string[]): Promise<Record<string, MediaUsagePlace[]>> {
    const unique = [...new Set(ids.map((s) => s.trim()).filter(Boolean))];
    if (unique.length > MEDIA_USAGE_MAX_IDS) {
      throw new AppError(400, `Check at most ${MEDIA_USAGE_MAX_IDS} pictures at a time.`);
    }
    const result: Record<string, MediaUsagePlace[]> = {};
    for (const id of unique) result[id] = [];
    if (unique.length === 0) return result;

    const root = getTenantRoot();
    const snaps = await root.firestore.getAll(...unique.map((id) => media().doc(id)));
    const idsByUrl = new Map<string, string[]>();
    for (const s of snaps) {
      const url = s.exists ? (s.data() as MediaDoc).url : '';
      if (!url) continue;
      idsByUrl.set(url, [...(idsByUrl.get(url) ?? []), s.id]);
    }
    const urls = [...idsByUrl.keys()];
    if (urls.length === 0) return result;
    const add = (url: unknown, place: MediaUsagePlace) => {
      for (const id of idsByUrl.get(String(url)) ?? []) result[id].push(place);
    };

    const queries: Promise<void>[] = [];
    for (const { collection, field } of IMAGE_REF_LOCATIONS) {
      for (let i = 0; i < urls.length; i += IN_CHUNK) {
        const chunk = urls.slice(i, i + IN_CHUNK);
        queries.push(
          root
            .collection(collection)
            .where(field, 'in', chunk)
            .select('name', field)
            .get()
            .then((snap) => {
              for (const d of snap.docs) {
                const x = d.data();
                add(x[field], { kind: REF_KIND[collection], id: d.id, name: nameOf(x.name) });
              }
            })
        );
      }
    }
    const settings = root.collection('settings');
    const docs = root.firestore.getAll(
      settings.doc('store'),
      settings.doc('storefront_design'),
      settings.doc('storefront_menu')
    );
    const [, [store, design, menu]] = await Promise.all([Promise.all(queries), docs]);

    const s = (store.data() ?? {}) as Record<string, unknown>;
    if (s.logo) add(s.logo, { kind: 'STORE_LOGO', id: null, name: 'Store logo' });
    if (s.storefrontBackgroundUrl) {
      add(s.storefrontBackgroundUrl, {
        kind: 'STOREFRONT_BACKGROUND',
        id: null,
        name: 'Online store background',
      });
    }
    const banner = (design.data() as any)?.showcase?.bannerUrl;
    if (banner) add(banner, { kind: 'SHOWCASE_BANNER', id: null, name: 'Showcase banner' });
    const mains = (menu.data() as any)?.mains;
    if (Array.isArray(mains)) {
      for (const m of mains) {
        if (m?.imageUrl) {
          add(m.imageUrl, { kind: 'MENU_TILE', id: m.id ?? null, name: nameOf(m.name) });
        }
      }
    }

    for (const id of unique) {
      result[id].sort(
        (a, b) =>
          KIND_ORDER.indexOf(a.kind) - KIND_ORDER.indexOf(b.kind) ||
          a.name.localeCompare(b.name)
      );
    }
    return result;
  },

  async getFolders() {
    // Firestore has no DISTINCT — read all media, dedupe in memory. Folder
    // count per tenant is bounded so this is fine.
    const snap = await media().select('folder').get();
    const folders = new Set<string>();
    for (const d of snap.docs) {
      const f = (d.data() as { folder: string }).folder;
      if (f && f !== '') folders.add(f);
    }
    return Array.from(folders).sort();
  },
};
