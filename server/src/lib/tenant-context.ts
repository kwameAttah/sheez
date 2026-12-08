import { AsyncLocalStorage } from 'async_hooks';
import type { DocumentReference } from 'firebase-admin/firestore';
import { appDb } from './firestore.js';

/**
 * Per-request context.
 *
 * `tenantId`/`tenantSlug` are set once by `resolveTenant`. The branch fields are
 * filled in LATER by `resolveBranch` (which runs as a downstream middleware
 * inside the same AsyncLocalStorage scope) by mutating this same object — so the
 * store is intentionally a mutable holder, not a frozen value.
 */
interface TenantContext {
  tenantId: string;
  tenantSlug: string;
  // The tenant's ACTIVE custom domain host (e.g. "app.acme.com"), set once by
  // resolveTenant/resolvePublicTenant from tenants/{id}.customDomain when its
  // status is 'active'. Absent when the tenant has no active custom domain, in
  // which case public links fall back to the shared host. Read via
  // getTenantPublicBaseUrl() so every customer-facing link stays on the tenant's
  // branded origin.
  customDomainHost?: string;
  // Branch fields (populated by resolveBranch; absent on the public/bootstrap
  // paths that never run resolveBranch).
  branchId?: string;
  branchCode?: string;
  branchIds?: string[];
  allBranches?: boolean;
}

export const tenantStorage = new AsyncLocalStorage<TenantContext>();

/** The default/"Main" branch id used for single-branch tenants and backfill. */
export const DEFAULT_BRANCH_ID = 'main';

/**
 * Returns the Firestore DocumentReference rooted at /tenants/{tenantId} for
 * the active tenant. All Firestore-backed services derive their collection
 * refs from this so a missing filter can never leak across tenants.
 */
export function getTenantRoot(): DocumentReference {
  const ctx = tenantStorage.getStore();
  if (!ctx) {
    throw new Error('No tenant context available. Ensure resolveTenant middleware has run.');
  }
  return appDb().collection('tenants').doc(ctx.tenantId);
}

export function getTenantId(): string {
  const ctx = tenantStorage.getStore();
  if (!ctx) {
    throw new Error('No tenant context available. Ensure resolveTenant middleware has run.');
  }
  return ctx.tenantId;
}

export function getTenantSlug(): string {
  const ctx = tenantStorage.getStore();
  if (!ctx) {
    throw new Error('No tenant context available. Ensure resolveTenant middleware has run.');
  }
  return ctx.tenantSlug;
}

export function hasTenantContext(): boolean {
  return tenantStorage.getStore() !== undefined;
}

// ── Custom domain / public base URL ──────────────────────────────────────────

/** The active custom-domain host for this request, or undefined when none. */
export function getCustomDomainHost(): string | undefined {
  return tenantStorage.getStore()?.customDomainHost;
}

/**
 * The origin every customer-facing link (order-tracking SMS, pre-order email,
 * Paystack return callbacks) should be built on. Prefers the tenant's active
 * custom domain so the customer stays on the branded host through payment
 * redirects; otherwise falls back to the shared public site.
 *
 * The fallback is the literal `https://sheez-app.web.app` (not `config.appUrl`,
 * which defaults to a localhost URL) so a tenant with no custom domain gets a
 * byte-identical link to what the old hardcoded call sites produced.
 */
export function getTenantPublicBaseUrl(): string {
  const host = tenantStorage.getStore()?.customDomainHost;
  if (host) return `https://${host}`;
  return process.env.APP_URL || 'https://sheez-app.web.app';
}

// ── Branch context ──────────────────────────────────────────────────────────

/**
 * The active branch id for this request. Falls back to the default branch when
 * `resolveBranch` has run but (for any reason) left it unset, so write paths can
 * always stamp a concrete `branchId`. Throws only if there is no tenant context
 * at all.
 */
export function getBranchId(): string {
  const ctx = tenantStorage.getStore();
  if (!ctx) {
    throw new Error('No tenant context available. Ensure resolveTenant middleware has run.');
  }
  return ctx.branchId ?? DEFAULT_BRANCH_ID;
}

/** Branch ids the current user is a member of (empty for allBranches users). */
export function getBranchIds(): string[] {
  return tenantStorage.getStore()?.branchIds ?? [];
}

/** Whether the current user may act across all branches (admins). */
export function hasAllBranches(): boolean {
  return tenantStorage.getStore()?.allBranches === true;
}

/** Short branch code (e.g. "MAIN") used in human-facing receipt numbers. */
export function getBranchCode(): string | undefined {
  return tenantStorage.getStore()?.branchCode;
}

/** Set the resolved branch on the active context (used by resolveBranch). */
export function setBranchContext(ctx: {
  branchId: string;
  branchCode?: string;
  branchIds: string[];
  allBranches: boolean;
}): void {
  const store = tenantStorage.getStore();
  if (!store) {
    throw new Error('No tenant context available. Ensure resolveTenant middleware has run.');
  }
  store.branchId = ctx.branchId;
  store.branchCode = ctx.branchCode;
  store.branchIds = ctx.branchIds;
  store.allBranches = ctx.allBranches;
}
