import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { uploadPublicObject } from './media.service.js';

/**
 * Platform image library — the console's cross-store picture pool for
 * assigning product photos during onboarding (SYSTEM_ADMIN only).
 *
 * Two sources, one list:
 *  - `platform_image_library` (top-level): images console staff upload — the
 *    permanent, curated set;
 *  - every tenant's own media collection (images only, newest first) —
 *    included FOR NOW so the library starts full of real food photography.
 *    Switch it off later by setting
 *    platform_config/singleton.imageLibrary.includeTenantUploads = false
 *    (raw-doc flag, no code change or deploy needed).
 *
 * ASSIGNMENT ALWAYS COPIES (assignProductImage): the GCS object is copied into
 * the TARGET store's own media library and the product points at ITS copy.
 * Referencing another store's URL directly would break the day the owning
 * store deletes that media — clearImageReferences (media.service.ts) only
 * nulls references inside the owning tenant, so a cross-tenant reference
 * would 404 silently on the borrower's POS and storefront.
 */

const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';
const PER_TENANT_LIMIT = 200;
const PLATFORM_LIMIT = 500;
const DEFAULT_LIST_LIMIT = 400;

// Lazy init so importing this module doesn't blow up when GCS creds are
// absent (same pattern as media.service).
let _storage: Storage | null = null;
function storage() {
  if (!_storage) _storage = new Storage();
  return _storage;
}

function platformLib() {
  return appDb().collection('platform_image_library');
}

function safeObjectName(name: string): string {
  return name.replace(/[^a-zA-Z0-9._-]/g, '_');
}

export interface LibraryImageRow {
  id: string;
  url: string;
  name: string;
  alt: string | null;
  /** 'PLATFORM' for console uploads, else the source store's slug. */
  source: string;
  tenantId: string | null;
  mimeType: string | null;
  createdAt: Date | null;
}

interface StoredImageDoc {
  filename: string; // GCS object path
  originalName: string;
  originalNameLower: string;
  url: string;
  mimeType: string;
  size: number;
  alt: string | null;
  altLower: string | null;
  uploadedById: string;
  uploadedByName: string | null;
  createdAt: Timestamp;
}

/** The "later" switch: hide tenant uploads once the curated set is enough. */
async function includeTenantUploads(): Promise<boolean> {
  const snap = await appDb().collection('platform_config').doc('singleton').get();
  const cfg = (snap.data()?.imageLibrary ?? {}) as { includeTenantUploads?: boolean };
  return cfg.includeTenantUploads !== false;
}

export interface ImageLibraryConfig {
  includeTenantUploads: boolean;
}

export const imageLibraryService = {
  async getConfig(): Promise<ImageLibraryConfig> {
    return { includeTenantUploads: await includeTenantUploads() };
  },

  /** Console toggle for the "later" switch — merge-write, other keys untouched. */
  async updateConfig(input: { includeTenantUploads: boolean }): Promise<ImageLibraryConfig> {
    await appDb()
      .collection('platform_config')
      .doc('singleton')
      .set(
        {
          imageLibrary: { includeTenantUploads: input.includeTenantUploads },
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    return { includeTenantUploads: input.includeTenantUploads };
  },

  /** Merged library, newest first, in-memory search over name/alt/source. */
  async list(params: { search?: string; limit?: number }): Promise<LibraryImageRow[]> {
    const { search, limit = DEFAULT_LIST_LIMIT } = params;
    const rows: LibraryImageRow[] = [];

    const [platformSnap, withTenants] = await Promise.all([
      platformLib().orderBy('createdAt', 'desc').limit(PLATFORM_LIMIT).get(),
      includeTenantUploads(),
    ]);
    for (const d of platformSnap.docs) {
      const m = d.data() as StoredImageDoc;
      rows.push({
        id: d.id,
        url: m.url,
        name: m.originalName,
        alt: m.alt ?? null,
        source: 'PLATFORM',
        tenantId: null,
        mimeType: m.mimeType ?? null,
        createdAt: m.createdAt?.toDate?.() ?? null,
      });
    }

    if (withTenants) {
      const tenants = await appDb().collection('tenants').select('slug').get();
      const perTenant = await Promise.all(
        tenants.docs.map(async (t) => {
          const slug = ((t.data() as { slug?: string }).slug ?? t.id) as string;
          try {
            const snap = await appDb()
              .collection('tenants')
              .doc(t.id)
              .collection('media')
              .orderBy('createdAt', 'desc')
              .limit(PER_TENANT_LIMIT)
              .get();
            return snap.docs.map((d) => {
              const m = d.data() as StoredImageDoc;
              return {
                id: d.id,
                url: m.url,
                name: m.originalName,
                alt: m.alt ?? null,
                source: slug,
                tenantId: t.id,
                mimeType: m.mimeType ?? null,
                createdAt: m.createdAt?.toDate?.() ?? null,
              } as LibraryImageRow;
            });
          } catch (err) {
            // One broken store must never take the whole library down.
            console.warn(`[image-library] skipping tenant ${slug}:`, err);
            return [] as LibraryImageRow[];
          }
        }),
      );
      for (const list of perTenant) {
        for (const r of list) {
          if (r.url && r.mimeType && r.mimeType.toLowerCase().startsWith('image/')) {
            rows.push(r);
          }
        }
      }
    }

    let result = rows;
    if (search && search.trim()) {
      const s = search.trim().toLowerCase();
      result = result.filter(
        (r) =>
          (r.name ?? '').toLowerCase().includes(s) ||
          (r.alt ?? '').toLowerCase().includes(s) ||
          r.source.toLowerCase().includes(s),
      );
    }
    result.sort((a, b) => (b.createdAt?.getTime() ?? 0) - (a.createdAt?.getTime() ?? 0));
    return result.slice(0, Math.min(Math.max(limit, 1), 1000));
  },

  /** Console upload into the permanent platform set. */
  async upload(
    file: { buffer: Buffer; mimetype: string; originalname: string; size: number },
    alt: string | null,
    by: { uid: string; email?: string | null },
  ): Promise<LibraryImageRow> {
    const objectPath = `platform/image-library/${Date.now()}-${safeObjectName(file.originalname)}`;
    const url = await uploadPublicObject(file, objectPath);
    const ref = await platformLib().add({
      filename: objectPath,
      originalName: file.originalname,
      originalNameLower: file.originalname.toLowerCase(),
      url,
      mimeType: file.mimetype,
      size: file.size,
      alt: alt ?? null,
      altLower: alt ? alt.toLowerCase() : null,
      uploadedById: by.uid,
      uploadedByName: by.email ?? null,
      createdAt: FieldValue.serverTimestamp(),
    });
    const saved = (await ref.get()).data() as StoredImageDoc;
    return {
      id: ref.id,
      url: saved.url,
      name: saved.originalName,
      alt: saved.alt ?? null,
      source: 'PLATFORM',
      tenantId: null,
      mimeType: saved.mimeType,
      createdAt: saved.createdAt?.toDate?.() ?? null,
    };
  },

  /** Platform rows only — tenant media belongs to its store's Media page. */
  async remove(id: string) {
    const ref = platformLib().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Library image not found');
    const data = doc.data() as StoredImageDoc;
    try {
      await storage().bucket(BUCKET).file(data.filename).delete({ ignoreNotFound: true });
    } catch (err) {
      console.warn('[image-library] object delete failed (doc still removed):', err);
    }
    await ref.delete();
    return { message: 'Library image deleted' };
  },

  /**
   * Assign a library image to one product by COPYING the object into the
   * target store's media library (folder "products", uploader "Platform
   * library") and pointing the product at its own copy.
   */
  async assignProductImage(
    targetTenantId: string,
    productId: string,
    source: { source: 'PLATFORM' | 'TENANT'; mediaId: string; tenantId?: string | null },
    by: { uid: string },
  ): Promise<{ url: string; mediaId: string }> {
    // 1. Resolve the source image doc.
    let src: StoredImageDoc;
    if (source.source === 'PLATFORM') {
      const snap = await platformLib().doc(source.mediaId).get();
      if (!snap.exists) throw new AppError(404, 'Library image not found');
      src = snap.data() as StoredImageDoc;
    } else {
      if (!source.tenantId) {
        throw new AppError(400, 'tenantId is required for tenant-sourced images');
      }
      const snap = await appDb()
        .collection('tenants')
        .doc(source.tenantId)
        .collection('media')
        .doc(source.mediaId)
        .get();
      if (!snap.exists) throw new AppError(404, 'Source image no longer exists in its store');
      src = snap.data() as StoredImageDoc;
    }
    if (!src.mimeType?.toLowerCase().startsWith('image/')) {
      throw new AppError(400, 'Only images can be assigned to products');
    }

    // 2. Target tenant + product must exist.
    const targetRoot = appDb().collection('tenants').doc(targetTenantId);
    const [tenantSnap, productSnap] = await Promise.all([
      targetRoot.get(),
      targetRoot.collection('products').doc(productId).get(),
    ]);
    if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');
    if (!productSnap.exists) throw new AppError(404, 'Product not found');
    const targetSlug = ((tenantSnap.data() as { slug?: string }).slug ?? targetTenantId) as string;

    // 3. Copy the object into the target store's own path.
    const destPath = `${targetSlug}/products/${Date.now()}-${safeObjectName(src.originalName || 'image')}`;
    try {
      const bucket = storage().bucket(BUCKET);
      const [copied] = await bucket.file(src.filename).copy(bucket.file(destPath));
      try {
        await copied.makePublic();
      } catch {
        // Uniform bucket-level access: objects are public via bucket policy.
      }
    } catch (err) {
      throw new AppError(
        500,
        `Could not copy the image into the store: ${err instanceof Error ? err.message : err}`,
      );
    }
    const url = `https://storage.googleapis.com/${BUCKET}/${encodeURIComponent(destPath)}`;

    // 4. Media doc in the target store — visible (and deletable) on its own
    //    Media page like any other image it owns.
    const mediaRef = await targetRoot.collection('media').add({
      filename: destPath,
      originalName: src.originalName,
      originalNameLower: (src.originalName || '').toLowerCase(),
      url,
      mimeType: src.mimeType,
      size: src.size ?? 0,
      alt: src.alt ?? null,
      altLower: src.altLower ?? null,
      folder: 'products',
      uploadedById: by.uid,
      uploadedByName: 'Platform library',
      createdAt: FieldValue.serverTimestamp(),
    });

    // 5. Point the product at ITS copy (same field productService.update writes).
    await targetRoot
      .collection('products')
      .doc(productId)
      .set({ image: url, updatedAt: FieldValue.serverTimestamp() }, { merge: true });

    return { url, mediaId: mediaRef.id };
  },
};
