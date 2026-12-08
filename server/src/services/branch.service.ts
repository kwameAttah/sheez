import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import {
  getTenantRoot,
  getTenantId,
  getBranchId,
  getBranchIds,
  hasAllBranches,
  DEFAULT_BRANCH_ID,
} from '../lib/tenant-context.js';
import { settingsService } from './settings.service.js';
import { AppError } from '../middleware/errorHandler.js';

export type StockMode = 'SHARED' | 'PER_BRANCH';
export type IdentityMode = 'CENTRAL' | 'PER_BRANCH';
/**
 * CENTRAL = one subscription for the whole store (default, exactly as before).
 * PER_BRANCH = each branch is billed separately, with its own price/term, and a
 * lapsed branch is paused on its own. Only settable when multi-branch is on.
 */
export type BillingMode = 'CENTRAL' | 'PER_BRANCH';

export interface BranchingConfig {
  multiBranchEnabled: boolean;
  stockMode: StockMode;
  identityMode: IdentityMode;
  billingMode: BillingMode;
  defaultBranchId: string;
}

interface BranchingConfigDoc extends BranchingConfig {
  updatedAt?: Timestamp;
}

interface BranchDoc {
  name: string;
  code: string;
  address: string | null;
  phone: string | null;
  email: string | null;
  logo: string | null;
  receiptHeader: string | null;
  receiptFooter: string | null;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

const DEFAULT_CONFIG: BranchingConfig = {
  multiBranchEnabled: false,
  stockMode: 'SHARED',
  identityMode: 'CENTRAL',
  billingMode: 'CENTRAL',
  defaultBranchId: DEFAULT_BRANCH_ID,
};

function branches() {
  return getTenantRoot().collection('branches');
}

function branchingRef() {
  return getTenantRoot().collection('settings').doc('branching');
}

// Small in-memory cache so the per-request resolveBranch middleware does not add
// a Firestore read on every call. Branching config changes rarely; a short TTL
// keeps it effectively free while staying fresh within ~30s of an admin change.
const CONFIG_TTL_MS = 30_000;
const configCache = new Map<string, { value: BranchingConfig; expires: number }>();

function shapeBranch(id: string, d: BranchDoc) {
  return {
    id,
    name: d.name,
    code: d.code,
    address: d.address ?? null,
    phone: d.phone ?? null,
    email: d.email ?? null,
    logo: d.logo ?? null,
    receiptHeader: d.receiptHeader ?? null,
    receiptFooter: d.receiptFooter ?? null,
    // Orders taken here go to the Kitchen Display unless switched off
    // (kitchen-routing.ts). Absent = on.
    kitchenDisplay: (d as { kitchenDisplay?: boolean }).kitchenDisplay !== false,
    isActive: d.isActive !== false,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}

export const branchService = {
  /**
   * Read the tenant's branching config. Returns sane defaults (multi-branch OFF)
   * WITHOUT writing when the doc doesn't exist yet, so un-migrated tenants and
   * read-only paths incur no write. Cached per-tenant for a short TTL.
   */
  async getConfig(): Promise<BranchingConfig> {
    const tenantId = getTenantId();
    const cached = configCache.get(tenantId);
    if (cached && cached.expires > Date.now()) return cached.value;

    const snap = await branchingRef().get();
    const value: BranchingConfig = snap.exists
      ? { ...DEFAULT_CONFIG, ...(snap.data() as BranchingConfigDoc) }
      : { ...DEFAULT_CONFIG };
    // Never let a malformed doc drop the default branch id.
    if (!value.defaultBranchId) value.defaultBranchId = DEFAULT_BRANCH_ID;

    configCache.set(tenantId, { value, expires: Date.now() + CONFIG_TTL_MS });
    return value;
  },

  invalidateConfigCache() {
    configCache.delete(getTenantId());
  },

  /**
   * Resolve the branch a report/dashboard query should be scoped to.
   *
   * Returns:
   *  - `null` → no branch filter (tenant-wide). Used when multi-branch is OFF
   *    (legacy behaviour; also avoids excluding un-backfilled docs that have no
   *    branchId field) OR when an allBranches user explicitly asks for "ALL".
   *  - a branchId → filter to that single branch.
   *
   * Throws 403 if the caller requests a branch / "ALL" they may not see.
   */
  async resolveReportBranch(requested?: string): Promise<string | null> {
    const config = await this.getConfig();
    if (!config.multiBranchEnabled) return null; // tenant-wide, exactly as today

    const all = hasAllBranches();
    const wantsAll = requested === 'ALL' || requested === 'all';
    if (wantsAll) {
      if (!all) throw new AppError(403, 'You are not allowed to view all branches');
      return null;
    }
    if (requested) {
      if (!all && !getBranchIds().includes(requested)) {
        throw new AppError(403, 'You do not have access to the selected branch');
      }
      return requested;
    }
    // Default: the caller's active branch.
    return getBranchId();
  },

  /**
   * Authorize the caller to act on a record that belongs to `branchId`
   * (e.g. reading or voiding a specific sale). No-op when multi-branch is OFF
   * (legacy: everything lives on the single default branch, tenant-wide).
   * allBranches users pass; everyone else must have the branch in their
   * membership — this closes the single-record cross-branch IDOR that the
   * list/report scoping alone does not cover.
   */
  async assertCanAccessBranch(branchId?: string | null): Promise<void> {
    const config = await this.getConfig();
    if (!config.multiBranchEnabled) return;
    if (hasAllBranches()) return;
    const target = branchId || config.defaultBranchId;
    if (!getBranchIds().includes(target)) {
      throw new AppError(403, 'You do not have access to this branch');
    }
  },

  /**
   * List branches the caller may act on. allBranches users (admins / managers
   * with view_all) see every branch; others see only the branches they belong
   * to — this powers the membership-filtered switcher.
   */
  async list(opts?: { includeInactive?: boolean }) {
    const snap = await branches().orderBy('createdAt', 'asc').get();
    const all = hasAllBranches();
    const member = new Set(getBranchIds());
    return snap.docs
      .map((d) => shapeBranch(d.id, d.data() as BranchDoc))
      .filter((b) => (opts?.includeInactive ? true : b.isActive))
      .filter((b) => all || member.has(b.id));
  },

  async getById(id: string) {
    const doc = await branches().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Branch not found');
    return shapeBranch(doc.id, doc.data() as BranchDoc);
  },

  /**
   * Whether orders taken at this branch go to the Kitchen Display. Always true
   * for a single-branch store (no read) and for a branch that never set it.
   */
  async sendsToKitchen(branchId: string): Promise<boolean> {
    const cfg = await this.getConfig();
    if (!cfg.multiBranchEnabled) return true;
    const doc = await branches().doc(branchId).get();
    return doc.data()?.kitchenDisplay !== false;
  },

  /** Returns the branch only if it exists AND is active, else null. */
  async getActive(id: string) {
    const doc = await branches().doc(id).get();
    if (!doc.exists) return null;
    const b = shapeBranch(doc.id, doc.data() as BranchDoc);
    return b.isActive ? b : null;
  },

  /**
   * All ACTIVE branches, WITHOUT the membership filter that `list()` applies.
   * Used by the public storefront branch picker (no logged-in user → membership
   * is irrelevant). Returns the minimal shape safe to expose publicly.
   */
  async listActivePublic(): Promise<
    Array<{ id: string; name: string; code: string; address: string | null }>
  > {
    const snap = await branches().orderBy('createdAt', 'asc').get();
    return snap.docs
      .map((d) => shapeBranch(d.id, d.data() as BranchDoc))
      .filter((b) => b.isActive)
      .map((b) => ({ id: b.id, name: b.name, code: b.code, address: b.address }));
  },

  /** Resolve an ACTIVE branch by its (case-insensitive) code, else null. */
  async getActiveByCode(code: string) {
    const norm = code.trim().toUpperCase();
    const snap = await branches().where('code', '==', norm).limit(1).get();
    if (snap.empty) return null;
    const d = snap.docs[0];
    const b = shapeBranch(d.id, d.data() as BranchDoc);
    return b.isActive ? b : null;
  },

  /**
   * Idempotently ensure the default "Main" branch and the branching config doc
   * exist, seeding identity from the tenant's existing store settings. Safe to
   * call repeatedly (used by the migration and when an admin first enables
   * multi-branch).
   */
  async ensureDefaultBranch() {
    const ref = branches().doc(DEFAULT_BRANCH_ID);
    const existing = await ref.get();
    if (!existing.exists) {
      const store = (await settingsService.get()) as {
        name?: string;
        address?: string | null;
        phone?: string | null;
        email?: string | null;
        logo?: string | null;
        receiptHeader?: string | null;
        receiptFooter?: string | null;
      };
      const now = FieldValue.serverTimestamp();
      await ref.set({
        name: store.name || 'Main Branch',
        code: 'MAIN',
        address: store.address ?? null,
        phone: store.phone ?? null,
        email: store.email ?? null,
        logo: store.logo ?? null,
        receiptHeader: store.receiptHeader ?? null,
        receiptFooter: store.receiptFooter ?? null,
        isActive: true,
        createdAt: now,
        updatedAt: now,
      });
    }

    const cfg = await branchingRef().get();
    if (!cfg.exists) {
      await branchingRef().set({
        ...DEFAULT_CONFIG,
        updatedAt: FieldValue.serverTimestamp(),
      });
      this.invalidateConfigCache();
    }
    return DEFAULT_BRANCH_ID;
  },

  async create(input: {
    name: string;
    code: string;
    address?: string | null;
    phone?: string | null;
    email?: string | null;
  }) {
    // Ensure the default branch/config exist so the first custom branch sits
    // alongside a real "Main".
    await this.ensureDefaultBranch();

    const code = input.code.trim().toUpperCase();
    if (!/^[A-Z0-9-]{1,12}$/.test(code)) {
      throw new AppError(400, 'Branch code must be 1–12 chars: A–Z, 0–9, hyphen');
    }
    // Codes must be unique (they appear in receipt numbers).
    const dupe = await branches().where('code', '==', code).limit(1).get();
    if (!dupe.empty) throw new AppError(409, `Branch code ${code} is already in use`);

    const now = FieldValue.serverTimestamp();
    const ref = await branches().add({
      name: input.name.trim(),
      code,
      address: input.address ?? null,
      phone: input.phone ?? null,
      email: input.email ?? null,
      logo: null,
      receiptHeader: null,
      receiptFooter: null,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    return this.getById(ref.id);
  },

  async update(
    id: string,
    input: Partial<{
      name: string;
      address: string | null;
      phone: string | null;
      email: string | null;
      logo: string | null;
      receiptHeader: string | null;
      receiptFooter: string | null;
      kitchenDisplay: boolean;
      isActive: boolean;
    }>,
  ) {
    const ref = branches().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Branch not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    for (const [k, v] of Object.entries(input)) {
      if (v === undefined) continue;
      patch[k] = v;
    }
    await ref.update(patch);
    return this.getById(id);
  },

  /** Soft-delete only — hard delete would orphan branchId references. */
  async deactivate(id: string) {
    if (id === DEFAULT_BRANCH_ID) {
      throw new AppError(400, 'The default branch cannot be deactivated');
    }
    // Block deactivation while a POS session is still open in this branch — its
    // cash would be stranded and it would vanish from the (membership-filtered)
    // switcher before being closed.
    const openSession = await getTenantRoot()
      .collection('sessions')
      .where('branchId', '==', id)
      .where('status', '==', 'OPEN')
      .limit(1)
      .get();
    if (!openSession.empty) {
      throw new AppError(409, 'Close the open POS session in this branch before deactivating it');
    }
    await this.update(id, { isActive: false });
    return { message: 'Branch deactivated' };
  },

  async updateConfig(input: Partial<Omit<BranchingConfig, 'defaultBranchId'>>) {
    await this.ensureDefaultBranch();
    const before = await this.getConfig();

    // Per-branch billing only makes sense with multi-branch on. Guard against
    // turning it on for a single-location store (the multi-branch flag may be in
    // this same patch, so check the effective post-patch value).
    const effectiveMultiBranch =
      input.multiBranchEnabled ?? before.multiBranchEnabled;
    if (input.billingMode === 'PER_BRANCH' && !effectiveMultiBranch) {
      throw new AppError(
        400,
        'Per-branch billing requires multi-branch to be enabled first.',
      );
    }
    // Turning multi-branch OFF must not leave billing stranded in per-branch.
    if (input.multiBranchEnabled === false && before.billingMode === 'PER_BRANCH') {
      input = { ...input, billingMode: 'CENTRAL' };
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    for (const [k, v] of Object.entries(input)) {
      if (v === undefined) continue;
      patch[k] = v;
    }
    await branchingRef().set(patch, { merge: true });
    this.invalidateConfigCache();

    // Switching to PER_BRANCH for the first time: seed the default branch's
    // stock from the catalog so the active branch isn't empty. Lazy import
    // avoids a module cycle (stock-mode imports this service).
    if (input.stockMode === 'PER_BRANCH' && before.stockMode !== 'PER_BRANCH') {
      const { seedBranchStockFromCatalog } = await import('./stock-mode.js');
      await seedBranchStockFromCatalog(before.defaultBranchId);
    }

    return this.getConfig();
  },
};
