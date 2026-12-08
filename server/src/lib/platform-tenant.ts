import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from './firestore.js';

/**
 * The platform's OWN tenant — the only place a console operator's login lives.
 *
 * WHY THIS EXISTS. Every authenticated request carries a `tenantId` custom
 * claim, because `verifyUser` reads `tenants/{claims.tenantId}/users/{uid}`.
 * Platform staff need one too, so historically they were homed on whichever
 * CUSTOMER STORE they happened to be created against. That is a shared
 * credential in all but name, and it leaked in three directions:
 *
 *   1. `trackActivity` bumped that store's `lastActivityAt` on every console
 *      request, so the Stores list reported the OPERATOR as the shop trading;
 *   2. the staff user doc sat in the shop's `users` collection, inflating its
 *      active-user count and eating a seat of its `maxUsers`;
 *   3. any tenant-scoped call made WITHOUT an `x-acting-tenant` header ran
 *      against that shop's live data, and `/auth/touch` wrote LOGIN rows into
 *      its audit trail.
 *
 * So staff get their own tenant: real enough that `resolveTenant` and
 * `resolveBranch` behave normally, flagged `isPlatform: true` so it is NOT a
 * store — excluded from the console Stores list and its stat cards, from
 * platform analytics, and from the public restaurant directory.
 *
 * It holds no products, no sales and no billing map; the SYSTEM_ADMIN bypass in
 * `enforceSubscriptionExpiry` and the fail-open default in `branchService`
 * cover the rest, so nothing needs seeding beyond the doc itself.
 *
 * The flag — never the slug or the id — is the test. `isPlatform === true` also
 * means a doc that predates the field can never match by accident (Firestore's
 * `==` never matches a missing field), which is exactly the behaviour we want
 * for six live customer tenants.
 */

/** Fixed doc id AND slug: unmistakable in a log line, unusable as a shop. */
export const PLATFORM_TENANT_ID = 'sheez-platform';
export const PLATFORM_TENANT_SLUG = 'sheez-platform';
export const PLATFORM_TENANT_NAME = 'Sheez (platform)';

export interface PlatformTenantRef {
  id: string;
  slug: string;
}

/** True for the platform's own tenant doc. Everything else is a store. */
export function isPlatformTenantData(data: unknown): boolean {
  return (
    !!data &&
    typeof data === 'object' &&
    (data as { isPlatform?: unknown }).isPlatform === true
  );
}

// Resolved once per process per 5 min — read on the staff-creation path and by
// the console list filter, never in the hot request path.
let cached: { ref: PlatformTenantRef | null; at: number } | null = null;
const CACHE_MS = 5 * 60 * 1000;

/** The platform tenant, or null if it has not been created yet. */
export async function findPlatformTenant(): Promise<PlatformTenantRef | null> {
  if (cached && Date.now() - cached.at < CACHE_MS) return cached.ref;
  const snap = await appDb()
    .collection('tenants')
    .where('isPlatform', '==', true)
    .limit(1)
    .get();
  const ref = snap.empty
    ? null
    : {
        id: snap.docs[0].id,
        slug: (snap.docs[0].data() as { slug?: string }).slug ?? snap.docs[0].id,
      };
  cached = { ref, at: Date.now() };
  return ref;
}

export function invalidatePlatformTenantCache() {
  cached = null;
}

/**
 * Idempotent: returns the platform tenant, creating it if this deployment has
 * never had one. `status: 'ACTIVE'` so `resolveTenant` lets a staff session
 * through; no `billing` map, so the subscription guard stays fail-open.
 */
export async function ensurePlatformTenant(): Promise<PlatformTenantRef> {
  const found = await findPlatformTenant();
  if (found) return found;

  const ref = appDb().collection('tenants').doc(PLATFORM_TENANT_ID);
  const now = FieldValue.serverTimestamp();
  await ref.set(
    {
      slug: PLATFORM_TENANT_SLUG,
      name: PLATFORM_TENANT_NAME,
      status: 'ACTIVE',
      isPlatform: true,
      ownerEmail: '',
      maxUsers: 100,
      maxProducts: 0,
      schemaVersion: 1,
      createdAt: now,
      updatedAt: now,
    },
    { merge: true },
  );
  invalidatePlatformTenantCache();
  return { id: PLATFORM_TENANT_ID, slug: PLATFORM_TENANT_SLUG };
}
