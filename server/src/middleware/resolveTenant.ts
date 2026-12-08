import { Request, Response, NextFunction } from 'express';
import { tenantStorage } from '../lib/tenant-context.js';
import { appDb } from '../lib/firestore.js';
import { AppError } from './errorHandler.js';

/**
 * The tenant's active custom-domain host, or undefined. Only an 'active'
 * customDomain contributes a host — a 'pending'/'disabled' domain must never
 * change link generation (its cert may not be live yet).
 */
function activeCustomDomainHost(data: FirebaseFirestore.DocumentData): string | undefined {
  const cd = data.customDomain as { host?: unknown; status?: unknown } | undefined;
  if (cd && cd.status === 'active' && typeof cd.host === 'string' && cd.host) {
    return cd.host;
  }
  return undefined;
}

/**
 * Resolves tenant from JWT (req.tenantId set by authenticate middleware).
 * Reads tenant status from Firestore (tenants/{id}) — there is no per-tenant
 * Postgres client anymore — and wraps downstream execution in the tenant context.
 */
export const resolveTenant = async (req: Request, _res: Response, next: NextFunction) => {
  try {
    const tenantId = req.tenantId;
    if (!tenantId) throw new AppError(401, 'Tenant context required');

    const doc = await appDb().collection('tenants').doc(tenantId).get();
    if (!doc.exists) throw new AppError(404, 'Tenant not found');
    const tenant = doc.data() as { slug: string; status: string };

    // Platform staff acting on a tenant (x-acting-tenant, SYSTEM_ADMIN-only)
    // must reach it whatever its status — a suspended or half-set-up store is
    // precisely when support needs in. Mirrors the SYSTEM_ADMIN exemption in
    // enforceSubscriptionExpiry. Normal sessions keep the hard blocks.
    if (!req.actingTenantId) {
      if (tenant.status === 'SUSPENDED') {
        throw new AppError(403, 'This account has been suspended. Please contact support.');
      }
      if (tenant.status === 'ARCHIVED') {
        throw new AppError(403, 'This account has been archived.');
      }
      if (tenant.status === 'PENDING_SETUP') {
        throw new AppError(503, 'Account setup is still in progress. Please try again shortly.');
      }
    }

    req.tenantSlug = tenant.slug;
    // Hand the denormalized billing map to enforceSubscriptionExpiry (next in
    // the chain) so it needn't re-read the tenant doc. Absent map = enforcement
    // off for this tenant.
    req.tenantBilling = (doc.data() as { billing?: import('../lib/billing-state.js').TenantBillingFields }).billing ?? null;
    tenantStorage.run(
      { tenantId, tenantSlug: tenant.slug, customDomainHost: activeCustomDomainHost(doc.data()!) },
      () => next(),
    );
  } catch (error) {
    next(error);
  }
};

/**
 * Resolves tenant from URL slug for public routes (/api/public/:tenantSlug/...).
 */
export const resolvePublicTenant = async (req: Request, _res: Response, next: NextFunction) => {
  try {
    const tenantSlug = req.params.tenantSlug;
    if (!tenantSlug) throw new AppError(400, 'Tenant slug is required');

    const snap = await appDb().collection('tenants').where('slug', '==', tenantSlug).limit(1).get();
    if (snap.empty) throw new AppError(404, 'Store not found');
    const doc = snap.docs[0];
    const tenant = doc.data() as { slug: string; status: string };

    if (tenant.status !== 'ACTIVE' && tenant.status !== 'TRIAL') {
      throw new AppError(403, 'This store is currently unavailable.');
    }

    req.tenantId = doc.id;
    req.tenantSlug = tenant.slug;
    tenantStorage.run(
      { tenantId: doc.id, tenantSlug: tenant.slug, customDomainHost: activeCustomDomainHost(doc.data()!) },
      () => next(),
    );
  } catch (error) {
    next(error);
  }
};
