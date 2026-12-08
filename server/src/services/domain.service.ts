import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { auditService } from './super-admin/audit.service.js';
import { featureService } from './super-admin/feature.service.js';

/**
 * Custom domains (tenant white-label).
 *
 * A tenant can run the whole app on its own host (e.g. `app.acme.com`) by
 * attaching that host to the shared Firebase Hosting site. Because the Hosting
 * rewrites (`/api/** → Cloud Run`, `** → /index.html`) are bound to the site and
 * the web client calls a relative same-origin `/api`, the SPA + API work on any
 * attached host with no rebuild. This service owns the *application* side of
 * that: the tenant↔host mapping and its lifecycle.
 *
 * Two coordinated writes, kept in one transaction:
 *   - `tenants/{tenantId}.customDomain` — the tenant's primary domain + status.
 *   - `domains/{normalizedHost}`        — a reverse index whose doc id IS the
 *                                         host, giving cross-tenant uniqueness by
 *                                         construction and O(1) host→tenant lookup.
 *
 * Provisioning is platform-staff only (these routes live under the super-admin
 * surface) and gated by the `custom_domain` entitlement. Only an `active`
 * domain ever changes link generation — a `pending` host's TLS cert may not be
 * live yet (see resolveTenant.activeCustomDomainHost / getTenantPublicBaseUrl).
 */

export const CUSTOM_DOMAIN_FEATURE_KEY = 'custom_domain';

export type CustomDomainStatus = 'none' | 'pending' | 'active' | 'disabled';

export interface CustomDomain {
  host: string;
  status: CustomDomainStatus;
  kind: string; // 'full' (whole app) for this rollout; reserved: 'storefront'
  provider: string; // 'firebase-hosting'
  requestedAt?: unknown;
  verifiedAt?: unknown;
  note?: string | null;
}

function tenantDoc(id: string) {
  return appDb().collection('tenants').doc(id);
}
function domainDoc(host: string) {
  return appDb().collection('domains').doc(host);
}

/**
 * Canonical host form used everywhere a host is written, looked up, or compared:
 * lowercase, no scheme, no path, no port, no trailing dot. `www` is NOT stripped
 * — it is a distinct identity; register both hosts if a tenant wants both.
 */
export function normalizeHost(raw: string): string {
  let h = (raw ?? '').trim().toLowerCase();
  h = h.replace(/^https?:\/\//, ''); // scheme
  h = h.split('/')[0]; // path
  h = h.split('?')[0]; // stray query
  h = h.split(':')[0]; // port
  h = h.replace(/\.+$/, ''); // trailing dot(s)
  return h;
}

// A dotted hostname of DNS labels — good enough to reject obvious junk before we
// ever ask Firebase Hosting to serve it. Firebase's own domain verification is
// the real authority on ownership.
const HOST_RE =
  /^(?=.{1,253}$)(?!-)([a-z0-9-]{1,63})(?<!-)(\.(?!-)([a-z0-9-]{1,63})(?<!-))+$/;

/** True for an already-normalized FQDN we're willing to attach. */
export function isValidHost(host: string): boolean {
  return !!host && HOST_RE.test(host);
}

function assertValidHost(host: string): void {
  if (!isValidHost(host)) {
    throw new AppError(400, 'Enter a valid domain like app.yourshop.com');
  }
}

async function assertEntitled(tenantId: string): Promise<void> {
  const features = await featureService.resolveFeaturesForTenant(tenantId);
  if (!features[CUSTOM_DOMAIN_FEATURE_KEY]) {
    throw new AppError(
      403,
      'This tenant is not entitled to custom domains. Enable the "custom_domain" feature for it first.',
    );
  }
}

export const domainService = {
  normalizeHost,

  /**
   * Register a host for a tenant as `pending`. Idempotent for the same
   * tenant+host. Enforces the `custom_domain` entitlement and cross-tenant host
   * uniqueness, and — since MVP is single-domain — retires the tenant's previous
   * host's reverse-index doc if it is being replaced.
   */
  async attachDomain(
    tenantId: string,
    rawHost: string,
    opts: { kind?: string; note?: string | null } = {},
    superAdminId?: string,
  ): Promise<CustomDomain> {
    const host = normalizeHost(rawHost);
    assertValidHost(host);
    await assertEntitled(tenantId);

    const kind = opts.kind ?? 'full';

    await appDb().runTransaction(async (tx) => {
      const tenantSnap = await tx.get(tenantDoc(tenantId));
      if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');
      const tenantData = tenantSnap.data() as Record<string, unknown>;
      const slug = String(tenantData.slug ?? '');

      const newDomainSnap = await tx.get(domainDoc(host));
      if (newDomainSnap.exists && newDomainSnap.data()!.tenantId !== tenantId) {
        throw new AppError(409, 'This domain is already assigned to another store');
      }

      // Replacing a different host? Read the old reverse-index doc up front (all
      // reads must precede writes in a Firestore transaction) so we can retire it.
      const prev = tenantData.customDomain as { host?: string } | undefined;
      const prevHost = typeof prev?.host === 'string' ? prev.host : undefined;
      if (prevHost && prevHost !== host) {
        const oldSnap = await tx.get(domainDoc(prevHost));
        if (oldSnap.exists && oldSnap.data()!.tenantId === tenantId) {
          tx.delete(domainDoc(prevHost));
        }
      }

      tx.set(
        domainDoc(host),
        {
          tenantId,
          slug,
          status: 'pending',
          kind,
          provider: 'firebase-hosting',
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );

      tx.set(
        tenantDoc(tenantId),
        {
          customDomain: {
            host,
            status: 'pending',
            kind,
            provider: 'firebase-hosting',
            requestedAt: FieldValue.serverTimestamp(),
            verifiedAt: null,
            note: opts.note ?? null,
          },
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    });

    if (superAdminId) {
      await auditService.log('TENANT', 'ATTACH_CUSTOM_DOMAIN', superAdminId, tenantId, undefined, {
        host,
        kind,
      });
    }

    return { host, status: 'pending', kind, provider: 'firebase-hosting', note: opts.note ?? null };
  },

  /**
   * Flip the tenant's pending domain to `active`. Call only after Firebase shows
   * the domain connected and its TLS cert issued — activating early serves TLS
   * errors to customers.
   */
  async verifyDomain(tenantId: string, superAdminId?: string): Promise<CustomDomain> {
    const snap = await tenantDoc(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Tenant not found');
    const cd = snap.data()!.customDomain as CustomDomain | undefined;
    if (!cd?.host) throw new AppError(400, 'This tenant has no custom domain to verify');
    const host = normalizeHost(cd.host);

    const batch = appDb().batch();
    batch.set(
      domainDoc(host),
      { status: 'active', updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    batch.set(
      tenantDoc(tenantId),
      {
        customDomain: { ...cd, host, status: 'active', verifiedAt: FieldValue.serverTimestamp() },
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    await batch.commit();

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'VERIFY_CUSTOM_DOMAIN',
        superAdminId,
        tenantId,
        { status: cd.status },
        { host, status: 'active' },
      );
    }
    return { ...cd, host, status: 'active' };
  },

  /**
   * Detach the tenant's custom domain: drop the reverse-index doc (so any host
   * bootstrap 404s immediately) and mark the tenant's record `disabled` (kept
   * for audit rather than deleted). The host must still be removed from Firebase
   * Hosting + Auth authorized domains by staff out of band.
   */
  async removeDomain(tenantId: string, superAdminId?: string): Promise<CustomDomain> {
    const snap = await tenantDoc(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Tenant not found');
    const cd = snap.data()!.customDomain as CustomDomain | undefined;
    if (!cd?.host) throw new AppError(400, 'This tenant has no custom domain to remove');
    const host = normalizeHost(cd.host);

    await appDb().runTransaction(async (tx) => {
      const dSnap = await tx.get(domainDoc(host));
      if (dSnap.exists && dSnap.data()!.tenantId === tenantId) {
        tx.delete(domainDoc(host));
      }
      tx.set(
        tenantDoc(tenantId),
        {
          customDomain: { ...cd, host, status: 'disabled' },
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    });

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'REMOVE_CUSTOM_DOMAIN',
        superAdminId,
        tenantId,
        { host, status: cd.status },
        { status: 'disabled' },
      );
    }
    return { ...cd, host, status: 'disabled' };
  },
};
