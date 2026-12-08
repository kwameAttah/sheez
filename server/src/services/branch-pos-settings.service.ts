import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getBranchId, getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { applyBranchPos, nextBranchPos, pickBranchPos } from '../lib/branch-pos-settings.js';
import { branchService } from './branch.service.js';
import { settingsService } from './settings.service.js';

/** POS settings per branch: see lib/branch-pos-settings.ts for the rules. */

function ref(branchId: string) {
  return getTenantRoot().collection('branch_pos_settings').doc(branchId);
}

type StoreSettingsDto = Awaited<ReturnType<typeof settingsService.get>>;

async function assertMultiBranch() {
  const cfg = await branchService.getConfig();
  if (!cfg.multiBranchEnabled) {
    throw new AppError(409, 'This store has one branch, so its POS settings are the store’s.');
  }
}

export const branchPosSettingsService = {
  /**
   * The store's settings as the ACTIVE branch's till should see them. A store
   * with one branch gets its settings back untouched, without a read.
   */
  async forActiveBranch<T extends StoreSettingsDto>(store: T) {
    const cfg = await branchService.getConfig();
    if (!cfg.multiBranchEnabled) return store;
    const branchId = getBranchId();
    const snap = await ref(branchId).get();
    const data = snap.data() as { values?: unknown; updatedAt?: Timestamp } | undefined;
    const merged = applyBranchPos(store, branchId, data?.values);
    // The offline sync decides whether to resend settings by this date, so a
    // change made for a branch has to move it.
    const branchAt = data?.updatedAt?.toDate();
    if (branchAt && branchAt.getTime() > store.updatedAt.getTime()) merged.updatedAt = branchAt;
    return merged;
  },

  /** Save POS settings for the active branch only. */
  async update(patch: unknown, userId: string) {
    await assertMultiBranch();
    const store = await settingsService.get();
    const branchId = getBranchId();
    const doc = ref(branchId);
    const current = (await doc.get()).data() as { values?: unknown } | undefined;
    const values = nextBranchPos(store, current?.values, pickBranchPos(patch));
    await doc.set({ values, updatedAt: FieldValue.serverTimestamp(), updatedBy: userId });
    return this.forActiveBranch(store);
  },

  /** The active branch goes back to following the store. */
  async reset(userId: string) {
    await assertMultiBranch();
    const store = await settingsService.get();
    await ref(getBranchId()).set({ values: {}, updatedAt: FieldValue.serverTimestamp(), updatedBy: userId });
    return this.forActiveBranch(store);
  },
};
