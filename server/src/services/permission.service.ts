import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { UserRole } from '../constants/enums.js';
import { getTenantRoot, getTenantId, hasTenantContext } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { permissionDefs, roleMatrix, systemOnlyKeys } from '../constants/permissions.js';

interface PermissionDoc {
  key: string;
  name: string;
  group: string;
  createdAt: Timestamp;
}

interface RolePermissionDoc {
  role: UserRole;
  permissionKey: string; // store key directly (no separate id table)
  createdAt: Timestamp;
}

function permissions() {
  return getTenantRoot().collection('permissions');
}

function rolePermissions() {
  return getTenantRoot().collection('role_permissions');
}

/**
 * Ledger of which default keys have already been OFFERED to each role. See
 * `syncPermissions` — this is what lets an admin revoke a default permission.
 */
function permissionSeed() {
  return getTenantRoot().collection('settings').doc('permission_seed');
}

function rolePermId(role: UserRole, key: string) {
  return `${role}__${key}`;
}

const CACHE_TTL_MS = 60_000;
const cache = new Map<string, { data: unknown; expiresAt: number }>();
const syncInFlight = new Map<string, Promise<void>>();

function getCached<T>(key: string): T | null {
  const entry = cache.get(key);
  if (!entry) return null;
  if (Date.now() > entry.expiresAt) {
    cache.delete(key);
    return null;
  }
  return entry.data as T;
}
function setCache(key: string, data: unknown) {
  cache.set(key, { data, expiresAt: Date.now() + CACHE_TTL_MS });
}

export const permissionService = {
  async syncPermissions(): Promise<void> {
    const tenantPrefix = hasTenantContext() ? getTenantId() : 'default';
    const syncKey = `${tenantPrefix}:perms-synced`;
    if (getCached(syncKey)) return;
    const existing = syncInFlight.get(syncKey);
    if (existing) return existing;

    const doSync = async () => {
      // Permissions: write any missing definitions.
      const allPermSnap = await permissions().get();
      const existingKeys = new Set(allPermSnap.docs.map((d) => d.id));
      const now = FieldValue.serverTimestamp();

      const missing = permissionDefs.filter((d) => !existingKeys.has(d.key));
      for (let i = 0; i < missing.length; i += 400) {
        const slice = missing.slice(i, i + 400);
        const batch = permissions().firestore.batch();
        for (const def of slice) {
          batch.set(permissions().doc(def.key), {
            key: def.key,
            name: def.name,
            group: def.group,
            createdAt: now,
          });
        }
        await batch.commit();
      }

      // Role permissions: seed each default key ONCE per role, then leave the
      // role alone.
      //
      // `role_permissions` stores only grants, so an absent key is ambiguous —
      // it can mean "this tenant predates the key and still needs it" or "an
      // admin deliberately turned it off". Deriving the seed set from the live
      // grants (as this used to) reads both as missing and re-adds them, which
      // silently undid every revocation an admin made, within the 60s cache TTL
      // or instantly on a cold instance. Recording what has already been
      // OFFERED separates the two cases: a key is seeded once, and after that
      // the role's grants belong to the admin. Keys added to the matrix in a
      // later release still reach existing tenants — they aren't in the ledger.
      const seedSnap = await permissionSeed().get();
      const offered = (seedSnap.data()?.seededKeys ?? {}) as Record<string, string[]>;
      const nextOffered: Record<string, string[]> = { ...offered };
      let ledgerChanged = false;

      for (const { role, keys } of roleMatrix) {
        const alreadyOffered = new Set(offered[role] ?? []);
        const unoffered = keys.filter((k) => !alreadyOffered.has(k));
        if (unoffered.length === 0) continue;
        ledgerChanged = true;
        nextOffered[role] = [...alreadyOffered, ...unoffered];

        // Tenants provisioned before this ledger existed already hold most of
        // their defaults; don't rewrite grants that are already there.
        const existingRPSnap = await rolePermissions().where('role', '==', role).get();
        const held = new Set(
          existingRPSnap.docs.map((d) => (d.data() as RolePermissionDoc).permissionKey)
        );
        const toGrant = unoffered.filter((k) => !held.has(k));
        for (let i = 0; i < toGrant.length; i += 400) {
          const slice = toGrant.slice(i, i + 400);
          const batch = rolePermissions().firestore.batch();
          for (const k of slice) {
            batch.set(rolePermissions().doc(rolePermId(role as UserRole, k)), {
              role,
              permissionKey: k,
              createdAt: now,
            });
          }
          await batch.commit();
        }
      }

      // Written LAST and only when something moved: a crash mid-seed leaves the
      // ledger untouched so the next sync retries, rather than marking keys
      // offered that were never granted.
      if (ledgerChanged) {
        await permissionSeed().set({ seededKeys: nextOffered, updatedAt: now }, { merge: true });
      }

      setCache(syncKey, true);
    };

    const promise = doSync().finally(() => syncInFlight.delete(syncKey));
    syncInFlight.set(syncKey, promise);
    return promise;
  },

  async listPermissions() {
    try {
      await this.syncPermissions();
    } catch (err) {
      console.error('[permission] syncPermissions failed (non-fatal):', (err as Error).message);
    }
    const snap = await permissions().orderBy('group', 'asc').orderBy('key', 'asc').get();
    const grouped = new Map<string, Array<{ id: string; key: string; name: string; group: string }>>();
    for (const d of snap.docs) {
      const data = d.data() as PermissionDoc;
      const list = grouped.get(data.group) ?? [];
      list.push({ id: d.id, key: data.key, name: data.name, group: data.group });
      grouped.set(data.group, list);
    }
    return Array.from(grouped.entries()).map(([group, perms]) => ({ group, permissions: perms }));
  },

  /**
   * [opts.fresh] skips the 60s cache. That cache is a per-process Map, but the
   * API runs on many Cloud Run instances: a PUT only clears the cache on the
   * instance that served it, so for up to a minute another instance can answer
   * the Roles editor's reload with the keys from before the save. The editor is
   * a cold admin screen, so it reads through; the hot authorization path
   * (`hasPermission`, `/permissions/me`) keeps the cache.
   */
  async getRolePermissions(role: UserRole, opts?: { fresh?: boolean }): Promise<string[]> {
    try {
      await this.syncPermissions();
    } catch (err) {
      console.error('[permission] syncPermissions failed (non-fatal):', (err as Error).message);
    }

    if (role === UserRole.ADMIN || role === UserRole.SYSTEM_ADMIN) {
      const snap = await permissions().select('key').get();
      return snap.docs.map((d) => (d.data() as { key: string }).key);
    }

    const tenantPrefix = hasTenantContext() ? getTenantId() : 'default';
    const cacheKey = `${tenantPrefix}:role-perms:${role}`;
    const cached = opts?.fresh ? null : getCached<string[]>(cacheKey);
    if (cached) return cached;

    const snap = await rolePermissions().where('role', '==', role).get();
    const keys = snap.docs.map((d) => (d.data() as RolePermissionDoc).permissionKey);
    setCache(cacheKey, keys);
    return keys;
  },

  /**
   * Replace a role's permission grants. When [callerRole] is provided and is
   * not SYSTEM_ADMIN, system-only keys are protected in BOTH directions: the
   * caller can neither grant them (stripped from the request) nor wipe an
   * existing grant it can't see (the delete-all-recreate below would otherwise
   * silently drop grants the caller's filtered Roles UI never rendered).
   * Omitting callerRole means a trusted script/system context — keys are
   * written exactly as given.
   */
  async setRolePermissions(role: UserRole, keys: string[], callerRole?: UserRole) {
    if (role === UserRole.ADMIN || role === UserRole.SYSTEM_ADMIN) {
      throw new AppError(
        400,
        'Cannot modify this role — ADMIN and System Admin always have all permissions'
      );
    }
    // Seed first, so the ledger is complete before this set becomes the role's
    // truth — otherwise a later sync could still be owed a default key and
    // would re-grant one this call deliberately leaves out. It also guarantees
    // the `permissions` collection exists for the validation below.
    await this.syncPermissions();

    // Validate all keys exist.
    const allPermsSnap = await permissions().select('key').get();
    const validKeys = new Set(allPermsSnap.docs.map((d) => (d.data() as { key: string }).key));
    const invalid = keys.filter((k) => !validKeys.has(k));
    if (invalid.length > 0) {
      throw new AppError(400, `Invalid permission keys: ${invalid.join(', ')}`);
    }

    // Delete all current role permissions for this role, then re-create.
    const existingSnap = await rolePermissions().where('role', '==', role).get();

    if (callerRole !== undefined && callerRole !== UserRole.SYSTEM_ADMIN) {
      const existingKeys = existingSnap.docs.map(
        (d) => (d.data() as RolePermissionDoc).permissionKey
      );
      keys = [
        ...new Set([
          ...keys.filter((k) => !systemOnlyKeys.includes(k)),
          ...existingKeys.filter((k) => systemOnlyKeys.includes(k)),
        ]),
      ];
    }

    for (let i = 0; i < existingSnap.docs.length; i += 400) {
      const slice = existingSnap.docs.slice(i, i + 400);
      const batch = rolePermissions().firestore.batch();
      slice.forEach((d) => batch.delete(d.ref));
      await batch.commit();
    }
    for (let i = 0; i < keys.length; i += 400) {
      const slice = keys.slice(i, i + 400);
      const batch = rolePermissions().firestore.batch();
      for (const k of slice) {
        batch.set(rolePermissions().doc(rolePermId(role, k)), {
          role,
          permissionKey: k,
          createdAt: FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }

    // Invalidate role cache for this role across tenants.
    for (const k of cache.keys()) {
      if (k.endsWith(`:role-perms:${role}`)) cache.delete(k);
    }

    return { role, permissions: keys };
  },

  async hasPermission(role: UserRole, key: string): Promise<boolean> {
    if (role === UserRole.ADMIN || role === UserRole.SYSTEM_ADMIN) return true;
    const keys = await this.getRolePermissions(role);
    return keys.includes(key);
  },

  clearCache() {
    cache.clear();
  },
};
