import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from './audit.service.js';

// ==================== Cache ====================
interface CacheEntry {
  data: any;
  expiresAt: number;
}
const cache = new Map<string, CacheEntry>();
const CACHE_TTL = 60_000; // 60 seconds

// ==================== Firestore ====================
function platformFeatures() {
  return appDb().collection('platform_features');
}
function tenantFeatures() {
  return appDb().collection('tenant_features');
}
// Deterministic id for a tenant↔feature override so upserts are O(1) (and the
// ETL writes the same id — see scripts/etl-central-to-firestore.ts).
function tfId(tenantId: string, featureId: string) {
  return `${tenantId}__${featureId}`;
}

function pfToDto(id: string, d: any) {
  return {
    id,
    key: d.key,
    name: d.name,
    description: d.description ?? null,
    group: d.group,
    isDefault: d.isDefault,
    sortOrder: d.sortOrder,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}

async function allPlatformFeatures() {
  const snap = await platformFeatures().get();
  return snap.docs
    .map((d) => ({ id: d.id, data: d.data() as any }))
    .sort(
      (a, b) =>
        String(a.data.group ?? '').localeCompare(String(b.data.group ?? '')) ||
        (a.data.sortOrder ?? 0) - (b.data.sortOrder ?? 0),
    );
}

// ==================== Service ====================
export const featureService = {
  async listPlatformFeatures() {
    const [feats, enabledSnap] = await Promise.all([
      allPlatformFeatures(),
      tenantFeatures().where('enabled', '==', true).get(),
    ]);
    const enabledCount = new Map<string, number>();
    for (const d of enabledSnap.docs) {
      const pfid = (d.data() as any).platformFeatureId as string;
      enabledCount.set(pfid, (enabledCount.get(pfid) ?? 0) + 1);
    }
    return feats.map((f) => ({
      ...pfToDto(f.id, f.data),
      _count: { tenantFeatures: enabledCount.get(f.id) ?? 0 },
    }));
  },

  async createPlatformFeature(
    input: {
      key: string;
      name: string;
      description?: string;
      group?: string;
      isDefault?: boolean;
      sortOrder?: number;
    },
    superAdminId: string,
  ) {
    const now = FieldValue.serverTimestamp();
    const ref = platformFeatures().doc();
    await ref.set({
      key: input.key,
      name: input.name,
      description: input.description ?? null,
      group: input.group ?? 'CORE',
      isDefault: input.isDefault ?? false,
      sortOrder: input.sortOrder ?? 0,
      createdAt: now,
      updatedAt: now,
    });
    const dto = pfToDto(ref.id, (await ref.get()).data());
    await auditService.log('FEATURE', 'CREATE_PLATFORM_FEATURE', superAdminId, undefined, undefined, dto);
    return dto;
  },

  async updatePlatformFeature(
    id: string,
    input: { name?: string; description?: string; group?: string; isDefault?: boolean; sortOrder?: number },
    superAdminId: string,
  ) {
    const ref = platformFeatures().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Platform feature not found');
    const existing = pfToDto(id, doc.data());

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) patch.name = input.name;
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.group !== undefined) patch.group = input.group;
    if (input.isDefault !== undefined) patch.isDefault = input.isDefault;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    await ref.set(patch, { merge: true });

    const dto = pfToDto(id, (await ref.get()).data());
    await auditService.log('FEATURE', 'UPDATE_PLATFORM_FEATURE', superAdminId, undefined, existing, dto);
    return dto;
  },

  async deletePlatformFeature(id: string, superAdminId: string) {
    const ref = platformFeatures().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Platform feature not found');
    const existing = pfToDto(id, doc.data());
    await ref.delete();
    await auditService.log('FEATURE', 'DELETE_PLATFORM_FEATURE', superAdminId, undefined, existing, undefined);
    return { success: true };
  },

  async getTenantFeatures(tenantId: string) {
    const [feats, ovSnap] = await Promise.all([
      allPlatformFeatures(),
      tenantFeatures().where('tenantId', '==', tenantId).get(),
    ]);
    const overrideMap = new Map<string, any>(
      ovSnap.docs.map((d) => [(d.data() as any).platformFeatureId, { id: d.id, ...(d.data() as any) }]),
    );
    return feats.map((f) => {
      const o = overrideMap.get(f.id);
      return {
        ...pfToDto(f.id, f.data),
        enabled: o ? o.enabled : f.data.isDefault,
        hasOverride: !!o,
        overrideId: o?.id ?? null,
      };
    });
  },

  async toggleTenantFeature(tenantId: string, featureId: string, enabled: boolean, superAdminId: string) {
    const fdoc = await platformFeatures().doc(featureId).get();
    if (!fdoc.exists) throw new AppError(404, 'Platform feature not found');

    const id = tfId(tenantId, featureId);
    await tenantFeatures().doc(id).set(
      { tenantId, platformFeatureId: featureId, enabled, enabledBy: superAdminId, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    cache.delete(`tenant:${tenantId}:features`);

    const key = (fdoc.data() as any).key;
    await auditService.log(
      'FEATURE',
      'TOGGLE_TENANT_FEATURE',
      superAdminId,
      tenantId,
      { featureKey: key, previousEnabled: !enabled },
      { featureKey: key, enabled },
    );
    return { id, tenantId, platformFeatureId: featureId, enabled };
  },

  async bulkToggleTenantFeatures(
    tenantId: string,
    features: { featureId: string; enabled: boolean }[],
    superAdminId: string,
  ) {
    const batch = appDb().batch();
    for (const f of features) {
      batch.set(
        tenantFeatures().doc(tfId(tenantId, f.featureId)),
        {
          tenantId,
          platformFeatureId: f.featureId,
          enabled: f.enabled,
          enabledBy: superAdminId,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    }
    await batch.commit();
    cache.delete(`tenant:${tenantId}:features`);

    await auditService.log(
      'FEATURE',
      'BULK_TOGGLE_TENANT_FEATURES',
      superAdminId,
      tenantId,
      undefined,
      { count: features.length },
    );
    return features.map((f) => ({ tenantId, platformFeatureId: f.featureId, enabled: f.enabled }));
  },

  async resolveFeaturesForTenant(tenantId: string): Promise<Record<string, boolean>> {
    const cacheKey = `tenant:${tenantId}:features`;
    const cached = cache.get(cacheKey);
    if (cached && Date.now() < cached.expiresAt) return cached.data;

    const [feats, ovSnap] = await Promise.all([
      allPlatformFeatures(),
      tenantFeatures().where('tenantId', '==', tenantId).get(),
    ]);
    const overrideMap = new Map<string, boolean>(
      ovSnap.docs.map((d) => [(d.data() as any).platformFeatureId, (d.data() as any).enabled as boolean]),
    );

    const result: Record<string, boolean> = {};
    for (const f of feats) {
      result[f.data.key] = overrideMap.has(f.id) ? overrideMap.get(f.id)! : f.data.isDefault;
    }
    // Every platform_features key resolves generically above — enabled per the
    // catalog's isDefault unless a tenant_features override says otherwise. So
    // features like `soup_buckets` need no code here: seeding their
    // platform_features doc (scripts/ensure-*.ts) is enough. `feedback_system`
    // and `gift_packages` ship isDefault:true (scripts/ensure-module-features.ts)
    // instead of the old force-true hardcode, so a per-tenant enabled:false
    // override can now actually hide them.
    cache.set(cacheKey, { data: result, expiresAt: Date.now() + CACHE_TTL });
    return result;
  },
};
