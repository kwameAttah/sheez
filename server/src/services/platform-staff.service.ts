import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { adminAuth, revokeUser, setUserClaims } from '../lib/auth-helpers.js';
import { generateTempPassword } from '../lib/passwords.js';
import { UserRole } from '../constants/enums.js';
import { ensurePlatformTenant, isPlatformTenantData } from '../lib/platform-tenant.js';

/**
 * Sheez platform staff + atomic RBAC.
 *
 * `platform_staff/{uid}` (top-level, Admin-SDK only) is the registry of
 * console operators and what each may touch. Grants are ATOMIC — per console
 * SECTION, per ACTION (read / edit / delete) — enforced by
 * middleware/staffGrants.ts: the /api/system gate maps method→action and
 * path→section mechanically, and requireStaffGrant() covers the handful of
 * SYSTEM_ADMIN-gated routes outside /system.
 *
 * BACKWARD COMPATIBLE BY DESIGN: a SYSTEM_ADMIN with NO platform_staff doc is
 * a legacy superuser (full access) — the original operators keep working with
 * zero migration and zero lockout risk. Enforcement begins the moment a doc
 * exists for a uid; `isActive: false` kills console access instantly (plus
 * Auth disable + token revocation) without touching custom claims.
 *
 * ⚠ WHEN A NEW CONSOLE FEATURE/SECTION SHIPS, EXTEND THE CATALOG:
 *   1. STAFF_SECTIONS below (+ the Flutter mirror in staff_page.dart),
 *   2. SECTION_ROUTES in middleware/staffGrants.ts (path → section),
 *   3. kConsoleSectionByPath in nav_destinations.dart (sidebar gating).
 * Unmapped paths FAIL OPEN (any active staff passes) so a forgotten entry
 * never breaks the console — but it also means no granularity until added.
 */

export const STAFF_SECTIONS = [
  'stores',
  'leads',
  'support',
  'audit',
  'providers',
  'whatsapp',
  'receipt',
  'media',
  'feature_flags',
  'marketplace',
  'subscription',
  'payouts',
  'branches',
  'custom_domain',
  'sms_wallet',
  'devices',
  'staff',
] as const;

export type StaffSection = (typeof STAFF_SECTIONS)[number];
export type StaffAction = 'read' | 'edit' | 'delete';
export type StaffGrants = Partial<Record<string, Partial<Record<StaffAction, boolean>>>>;

export interface ResolvedStaffAccess {
  /** false = legacy SYSTEM_ADMIN with no doc → full access. */
  exists: boolean;
  isActive: boolean;
  superuser: boolean;
  grants: StaffGrants;
}

interface StaffDoc {
  email: string;
  emailLower: string;
  name: string;
  isActive: boolean;
  superuser: boolean;
  grants: StaffGrants;
  homeTenantId: string;
  homeTenantSlug: string;
  createdAt?: Timestamp;
  createdBy?: { uid: string; email: string | null };
  updatedAt?: Timestamp;
}

function staff() {
  return appDb().collection('platform_staff');
}

/** Keep only known sections/actions and real booleans. */
export function sanitizeGrants(input: unknown): StaffGrants {
  const out: StaffGrants = {};
  if (!input || typeof input !== 'object') return out;
  for (const section of STAFF_SECTIONS) {
    const raw = (input as Record<string, unknown>)[section];
    if (!raw || typeof raw !== 'object') continue;
    const entry: Partial<Record<StaffAction, boolean>> = {};
    for (const action of ['read', 'edit', 'delete'] as const) {
      if ((raw as Record<string, unknown>)[action] === true) entry[action] = true;
    }
    if (Object.keys(entry).length) out[section] = entry;
  }
  return out;
}

function dto(uid: string, d: StaffDoc) {
  return {
    uid,
    name: d.name,
    email: d.email,
    isActive: d.isActive !== false,
    superuser: d.superuser === true,
    grants: d.grants ?? {},
    homeTenantSlug: d.homeTenantSlug ?? null,
    createdAt: d.createdAt?.toDate?.() ?? null,
    createdBy: d.createdBy?.email ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
    /** In the registry — grants apply. false = original operator (implicit superuser). */
    managed: true,
    lastLoginAt: null as Date | null,
  };
}

// 30s access cache (same in-memory pattern as permission.service) so the
// per-request gate costs one Firestore read per operator per window.
const accessCache = new Map<string, { at: number; access: ResolvedStaffAccess }>();
const ACCESS_CACHE_MS = 30_000;

interface PlatformUserRef {
  uid: string;
  tenantId: string;
  slug: string;
  email: string;
  name: string;
  /** false = a LEGACY home: this operator's login still lives in a customer store. */
  homeIsPlatform: boolean;
}

/**
 * Every SYSTEM_ADMIN user doc on the platform. Staff accounts are homed inside
 * a tenant — the platform's own now (see lib/platform-tenant.ts), historically
 * whichever store they were created against — so the only way to enumerate them
 * is a scan; cheap at this scale and only used by the Staff page and its
 * lifecycle actions. The platform tenant is listed FIRST so that an operator
 * mid-migration (a doc in both places) resolves to their new home.
 */
async function allPlatformUsers(): Promise<PlatformUserRef[]> {
  const tenants = await appDb().collection('tenants').select('slug', 'isPlatform').get();
  const ordered = [...tenants.docs].sort(
    (a, b) => Number(isPlatformTenantData(b.data())) - Number(isPlatformTenantData(a.data())),
  );
  const perTenant = await Promise.all(
    ordered.map(async (t) => {
      try {
        const snap = await appDb()
          .collection('tenants')
          .doc(t.id)
          .collection('users')
          .where('role', '==', UserRole.SYSTEM_ADMIN)
          .get();
        const slug = ((t.data() as { slug?: string }).slug ?? t.id) as string;
        const homeIsPlatform = isPlatformTenantData(t.data());
        return snap.docs.map((d) => {
          const u = d.data() as { email?: string; name?: string };
          return {
            uid: d.id,
            tenantId: t.id,
            slug,
            email: u.email ?? '',
            name: u.name ?? u.email ?? d.id,
            homeIsPlatform,
          } as PlatformUserRef;
        });
      } catch (err) {
        console.warn(`[platform-staff] scan skipped tenant ${t.id}:`, err);
        return [] as PlatformUserRef[];
      }
    }),
  );
  const seen = new Set<string>();
  const out: PlatformUserRef[] = [];
  for (const rows of perTenant) {
    for (const r of rows) {
      if (seen.has(r.uid)) continue;
      seen.add(r.uid);
      out.push(r);
    }
  }
  return out;
}

async function findPlatformUser(uid: string): Promise<PlatformUserRef | null> {
  return (await allPlatformUsers()).find((u) => u.uid === uid) ?? null;
}

/** Rename everywhere the name is shown: tenant user doc + Auth display name. */
async function syncDisplayName(uid: string, tenantId: string, name: string) {
  await appDb()
    .collection('tenants')
    .doc(tenantId)
    .collection('users')
    .doc(uid)
    .set(
      { name, nameLower: name.toLowerCase(), updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
  try {
    await adminAuth().updateUser(uid, { displayName: name });
  } catch {
    // Display name is cosmetic; the user doc is what the app renders.
  }
}

export const platformStaffService = {
  /** The gate's fast path. Missing doc = legacy superuser (see header). */
  async getAccess(uid: string): Promise<ResolvedStaffAccess> {
    const hit = accessCache.get(uid);
    if (hit && Date.now() - hit.at < ACCESS_CACHE_MS) return hit.access;

    const snap = await staff().doc(uid).get();
    const access: ResolvedStaffAccess = snap.exists
      ? (() => {
          const d = snap.data() as StaffDoc;
          return {
            exists: true,
            isActive: d.isActive !== false,
            superuser: d.superuser === true,
            grants: d.grants ?? {},
          };
        })()
      : { exists: false, isActive: true, superuser: true, grants: {} };
    accessCache.set(uid, { at: Date.now(), access });
    return access;
  },

  allowed(access: ResolvedStaffAccess, section: StaffSection, action: StaffAction): boolean {
    if (access.superuser) return true;
    return access.grants[section]?.[action] === true;
  },

  invalidateAccess(uid: string) {
    accessCache.delete(uid);
  },

  /**
   * The full staff directory: managed registry rows PLUS the original
   * operators — SYSTEM_ADMIN user docs found across every tenant that have no
   * registry row yet (implicit superusers). The originals surface with
   * managed:false so the console can show them and offer "bring under
   * management" instead of pretending they don't exist.
   */
  async list() {
    const [managedSnap, platformUsers] = await Promise.all([
      staff().get(),
      allPlatformUsers(),
    ]);
    // Where each login ACTUALLY lives wins over the registry's cached
    // homeTenantId — the two only differ while a relocation is half-done.
    const homeByUid = new Map(platformUsers.map((u) => [u.uid, u]));
    const managed = managedSnap.docs.map((d) => {
      const row = dto(d.id, d.data() as StaffDoc);
      const live = homeByUid.get(d.id);
      return {
        ...row,
        homeTenantSlug: live?.slug ?? row.homeTenantSlug,
        homeIsPlatform: live?.homeIsPlatform ?? false,
      };
    });
    const managedIds = new Set(managedSnap.docs.map((d) => d.id));

    const legacy = await Promise.all(
      platformUsers
        .filter((u) => !managedIds.has(u.uid))
        .map(async (u) => {
          const snap = await appDb()
            .collection('tenants')
            .doc(u.tenantId)
            .collection('users')
            .doc(u.uid)
            .get();
          const d = (snap.data() ?? {}) as {
            isActive?: boolean;
            lastLoginAt?: Timestamp | null;
          };
          return {
            uid: u.uid,
            name: u.name,
            email: u.email,
            isActive: d.isActive !== false,
            superuser: true,
            grants: {},
            homeTenantSlug: u.slug,
            homeIsPlatform: u.homeIsPlatform,
            createdAt: null,
            createdBy: null,
            updatedAt: null,
            managed: false,
            lastLoginAt: d.lastLoginAt?.toDate?.() ?? null,
          };
        }),
    );
    return [...managed, ...legacy].sort((a, b) => a.name.localeCompare(b.name));
  },

  /**
   * Bring an ORIGINAL operator under managed RBAC: creates their registry row
   * (grants apply from that moment). Their home tenant + identity are read
   * from wherever their SYSTEM_ADMIN user doc lives. An explicit [name]
   * renames them everywhere (registry, tenant user doc, Auth display name).
   */
  async adopt(
    uid: string,
    input: { superuser: boolean; grants: StaffGrants; name?: string },
    by: { uid: string; email: string | null },
  ) {
    const existing = await staff().doc(uid).get();
    if (existing.exists) throw new AppError(409, 'This account is already managed');

    const found = await findPlatformUser(uid);
    if (!found) throw new AppError(404, 'No SYSTEM_ADMIN account found for this uid');
    const name = input.name?.trim() || found.name;

    const now = FieldValue.serverTimestamp();
    await staff().doc(uid).set({
      email: found.email,
      emailLower: found.email.toLowerCase(),
      name,
      isActive: true,
      superuser: input.superuser,
      grants: sanitizeGrants(input.grants),
      homeTenantId: found.tenantId,
      homeTenantSlug: found.slug,
      createdAt: now,
      createdBy: { uid: by.uid, email: by.email ?? null },
      updatedAt: now,
    });
    if (name !== found.name) await syncDisplayName(uid, found.tenantId, name);
    this.invalidateAccess(uid);
    return dto(uid, (await staff().doc(uid).get()).data() as StaffDoc);
  },

  /** How many platform accounts would remain if [excludeUid] went away. */
  async countPlatformAccounts(excludeUid?: string): Promise<number> {
    const found = await allPlatformUsers();
    return found.filter((f) => f.uid !== excludeUid).length;
  },

  /**
   * Move a legacy operator OFF the customer store their login was created in
   * and onto the platform tenant. Idempotent — a staffer already at home is a
   * no-op, so the migration script can be re-run freely.
   *
   * Order is load-bearing: the new user doc is written BEFORE the claim moves,
   * and the old one is deleted only after, so a request in flight always finds
   * a user doc to verify against and never 401s mid-move. Tokens are revoked
   * last — the operator must sign in again to pick up the new `tenantId` claim,
   * because Firebase refreshes claims on token refresh, not on demand.
   */
  async relocateHomeToPlatform(uid: string) {
    const found = await findPlatformUser(uid);
    if (!found) throw new AppError(404, 'No platform account found for this uid');

    const home = await ensurePlatformTenant();
    if (found.homeIsPlatform || found.tenantId === home.id) {
      return { uid, email: found.email, moved: false, from: found.slug, to: home.slug };
    }

    const oldRef = appDb()
      .collection('tenants')
      .doc(found.tenantId)
      .collection('users')
      .doc(uid);
    const snap = await oldRef.get();
    if (!snap.exists) throw new AppError(404, 'Staff user doc vanished mid-move');

    await appDb()
      .collection('tenants')
      .doc(home.id)
      .collection('users')
      .doc(uid)
      .set(
        { ...(snap.data() as Record<string, unknown>), updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    await setUserClaims(uid, {
      tenantId: home.id,
      tenantSlug: home.slug,
      role: UserRole.SYSTEM_ADMIN,
    });
    await oldRef.delete();

    const registry = await staff().doc(uid).get();
    if (registry.exists) {
      await staff().doc(uid).set(
        {
          homeTenantId: home.id,
          homeTenantSlug: home.slug,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    }

    // The `tenant_email_lookups` directory row follows too. It is not in the
    // login path (a stale row grants nothing), but the console counts a store's
    // users from it and platform analytics totals them — so a row still saying
    // "this operator belongs to that shop" keeps the association we came here
    // to break, visibly, in the shop's own user count. Retargeted rather than
    // deleted, matching how deleteAccount preserves the directory.
    const lookups = await appDb()
      .collection('tenant_email_lookups')
      .where('tenantId', '==', found.tenantId)
      .get();
    for (const d of lookups.docs) {
      const row = d.data() as { userId?: string; emailLower?: string; email?: string };
      const mine =
        row.userId === uid ||
        (!!found.email && (row.emailLower ?? row.email ?? '').toLowerCase() === found.email.toLowerCase());
      if (!mine) continue;
      await d.ref.set(
        { tenantId: home.id, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    }

    await revokeUser(uid);
    this.invalidateAccess(uid);
    return { uid, email: found.email, moved: true, from: found.slug, to: home.slug };
  },

  /**
   * Strip platform access, keep the person and their history.
   *
   * Two shapes, decided by where the login lives:
   *
   *  - LEGACY (homed in a customer store): demote SYSTEM_ADMIN → ADMIN on both
   *    the user doc AND the custom claim (the app reads the doc, middleware
   *    reads the claim — both must move or access half-persists). They go back
   *    to being an ordinary admin of that store, which is what they were.
   *  - PLATFORM-HOMED: there is no store to hand them back to, and demoting
   *    would leave an ADMIN loose inside the platform's own tenant. Deactivate
   *    the login instead (user doc `isActive: false` + Auth disable). Same
   *    outcome as the legacy path in the only sense that matters — no console,
   *    no store — and every audit row they wrote stays attributed to them.
   *
   * Either way: tokens revoked so it lands immediately, registry row removed.
   */
  async revokePlatformAccess(uid: string) {
    const found = await findPlatformUser(uid);
    if (!found) throw new AppError(404, 'No platform account found for this uid');

    const userRef = appDb()
      .collection('tenants')
      .doc(found.tenantId)
      .collection('users')
      .doc(uid);

    if (found.homeIsPlatform) {
      await userRef.set(
        { isActive: false, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
      try {
        await adminAuth().updateUser(uid, { disabled: true });
      } catch (err) {
        console.warn('[platform-staff] auth disable on revoke failed:', err);
      }
    } else {
      await userRef.set(
        { role: UserRole.ADMIN, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
      await setUserClaims(uid, {
        tenantId: found.tenantId,
        tenantSlug: found.slug,
        role: UserRole.ADMIN,
      });
    }

    await revokeUser(uid);
    await staff().doc(uid).delete().catch(() => undefined);
    this.invalidateAccess(uid);
    return {
      uid,
      email: found.email,
      name: found.name,
      tenantSlug: found.slug,
      /** true = the login was deactivated rather than demoted into a store. */
      deactivated: found.homeIsPlatform,
    };
  },

  /**
   * Delete the LOGIN, keep the history. Removes exactly three things: the
   * Firebase Auth user, its tenant `users` doc, and the console grant row.
   *
   * Everything else the person touched stays exactly where it is — audit
   * trails, sales and sessions they rang up, and the `tenant_email_lookups`
   * directory row (a legacy record read only by a health diagnostic, the
   * retired portal's impersonation and analytics counts; it is NOT in the
   * login path, so a stale row grants nothing). Deleting history to tidy up a
   * departed account would silently rewrite who did what.
   *
   * Irreversible — the route refuses self-deletion and the last remaining
   * platform account.
   */
  async deleteAccount(uid: string) {
    const found = await findPlatformUser(uid);
    if (!found) throw new AppError(404, 'No platform account found for this uid');

    // Disable + revoke first so the session dies even if a later step fails.
    try {
      await adminAuth().updateUser(uid, { disabled: true });
      await revokeUser(uid);
    } catch (err) {
      console.warn('[platform-staff] disable before delete failed:', err);
    }
    try {
      await adminAuth().deleteUser(uid);
    } catch (err) {
      const code = (err as { code?: string }).code;
      if (code !== 'auth/user-not-found') throw err;
    }
    await appDb()
      .collection('tenants')
      .doc(found.tenantId)
      .collection('users')
      .doc(uid)
      .delete()
      .catch(() => undefined);
    await staff().doc(uid).delete().catch(() => undefined);

    this.invalidateAccess(uid);
    return { uid, email: found.email, name: found.name, tenantSlug: found.slug };
  },

  /**
   * Create a staff member: Firebase Auth user + SYSTEM_ADMIN claims homed on
   * the PLATFORM's own tenant + a user doc there + the platform_staff registry
   * doc. Returns the temp password ONCE.
   *
   * It used to home on the CREATOR's tenant, which is how every operator ended
   * up living inside a customer store: the first one was promoted in place with
   * scripts/promote-system-admin.ts, and each staffer minted afterwards
   * inherited that store. `creator` is now identity/audit only — never the home.
   */
  async create(
    input: { name: string; email: string; superuser: boolean; grants: StaffGrants },
    creator: { uid: string; email: string | null; tenantId: string; tenantSlug: string },
  ) {
    const home = await ensurePlatformTenant();
    const emailLower = input.email.toLowerCase().trim();
    const dup = await staff().where('emailLower', '==', emailLower).limit(1).get();
    if (!dup.empty) throw new AppError(409, 'This email is already a staff account');

    const tempPassword = generateTempPassword();
    let uid: string;
    try {
      const created = await adminAuth().createUser({
        email: emailLower,
        password: tempPassword,
        displayName: input.name,
        disabled: false,
      });
      uid = created.uid;
    } catch (err) {
      const code = (err as { code?: string }).code;
      if (code === 'auth/email-already-exists') {
        throw new AppError(
          409,
          'This email already has a Sheez account. To promote an existing user, use scripts/promote-system-admin.ts.',
        );
      }
      throw err;
    }

    await setUserClaims(uid, {
      tenantId: home.id,
      tenantSlug: home.slug,
      role: UserRole.SYSTEM_ADMIN,
    });

    const now = FieldValue.serverTimestamp();
    // Home-tenant user doc (verifyUser reads it on every request).
    await appDb()
      .collection('tenants')
      .doc(home.id)
      .collection('users')
      .doc(uid)
      .set({
        email: emailLower,
        emailLower,
        name: input.name,
        nameLower: input.name.toLowerCase(),
        phone: null,
        role: UserRole.SYSTEM_ADMIN,
        isActive: true,
        mustChangePassword: true,
        createdAt: now,
        updatedAt: now,
        lastLoginAt: null,
      });

    await staff().doc(uid).set({
      email: emailLower,
      emailLower,
      name: input.name,
      isActive: true,
      superuser: input.superuser,
      grants: sanitizeGrants(input.grants),
      homeTenantId: home.id,
      homeTenantSlug: home.slug,
      createdAt: now,
      createdBy: { uid: creator.uid, email: creator.email ?? null },
      updatedAt: now,
    });

    this.invalidateAccess(uid);
    const saved = (await staff().doc(uid).get()).data() as StaffDoc;
    return { staff: dto(uid, saved), tempPassword };
  },

  /** Update grants / name / superuser / active state. Grants replace wholesale. */
  async update(
    uid: string,
    patch: { name?: string; superuser?: boolean; grants?: StaffGrants; isActive?: boolean },
  ) {
    const ref = staff().doc(uid);
    const snap = await ref.get();
    if (!snap.exists) {
      throw new AppError(
        404,
        'Not a console-managed staff account (original operators have implicit full access).',
      );
    }

    const write: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (patch.name !== undefined) write.name = patch.name;
    if (patch.superuser !== undefined) write.superuser = patch.superuser;
    if (patch.grants !== undefined) write.grants = sanitizeGrants(patch.grants);
    if (patch.isActive !== undefined) write.isActive = patch.isActive;
    await ref.set(write, { merge: true });

    if (patch.isActive !== undefined) {
      // Hard lock/unlock: Auth disable + token revocation, so a deactivated
      // staffer is out NOW, not when their ID token expires.
      try {
        await adminAuth().updateUser(uid, { disabled: !patch.isActive });
        if (!patch.isActive) await revokeUser(uid);
      } catch (err) {
        console.warn('[platform-staff] auth enable/disable failed:', err);
      }
    }
    if (patch.name !== undefined) {
      // Rename everywhere it shows — the app renders the TENANT user doc's
      // name (via /auth/me), not the registry's.
      const home = (snap.data() as StaffDoc).homeTenantId;
      await syncDisplayName(uid, home, patch.name).catch((err) =>
        console.warn('[platform-staff] rename sync failed:', err),
      );
    }

    this.invalidateAccess(uid);
    return dto(uid, (await ref.get()).data() as StaffDoc);
  },

  /** Fresh temp password, shown once; next login forces a change. */
  async resetPassword(uid: string) {
    const snap = await staff().doc(uid).get();
    if (!snap.exists) throw new AppError(404, 'Not a console-managed staff account');
    const d = snap.data() as StaffDoc;

    const tempPassword = generateTempPassword();
    await adminAuth().updateUser(uid, { password: tempPassword });
    await appDb()
      .collection('tenants')
      .doc(d.homeTenantId)
      .collection('users')
      .doc(uid)
      .set(
        { mustChangePassword: true, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    return { tempPassword, email: d.email, name: d.name };
  },
};
