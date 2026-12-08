/**
 * POS settings per branch.
 *
 * Settings → POS is stored once for the store (`settings/store`). A multi-branch
 * store may give a branch its own values for the keys below; they are kept
 * apart, in `branch_pos_settings/{branchId}.values`, and laid over the store's
 * when that branch's till asks for its settings.
 *
 * A branch holds ONLY the values that differ from the store's. So a branch
 * nobody edited follows the store, a value set back to the store's stops being
 * an exception, and a later store-wide change still reaches every branch that
 * has not chosen otherwise. No backfill: absent means "same as the store".
 *
 * `receiptTemplates` (Settings → Receipts: which copies print, paper, text size,
 * what each shows) is one of them, held and compared as a WHOLE: a branch
 * either has its own receipt layouts or follows the store's.
 *
 * Every key here only changes what the till shows, prints or how it alerts. None is
 * read by the server's sale, stock or money paths, which is what makes it safe
 * for two branches to differ. Do not add a key the server acts on (tax, stock
 * tracking, payments) without thinking that through.
 */
export const BRANCH_POS_KEYS = [
  'posDefaultOrderType',
  'posDefaultPayment',
  'posShowOrderType',
  'posShowTableSelect',
  'posShowKitchenNotes',
  'posShowCustomer',
  'posShowPaymentMethod',
  'posShowSplitPayment',
  'posShowCoupon',
  'posGroupedMenu',
  'posShowSalesTotal',
  'posPrintReceipt',
  'posShowSmsReceipt',
  'posShowSessionCloseTotal',
  'offlineModeEnabled',
  'posOnlineOrderSound',
  'posOnlineOrderSoundName',
  'posOnlineOrderAlertStyle',
  'posOnlineOrderReminders',
  'customerDisplayEnabled',
  'posItemStyle',
  'posCategoryStyle',
  'posTextSize',
  'posImageSize',
  'receiptTemplates',
] as const;

export type BranchPosKey = (typeof BRANCH_POS_KEYS)[number];
export type BranchPosValue = string | boolean | Record<string, unknown>;
export type BranchPosValues = Partial<Record<BranchPosKey, BranchPosValue>>;

const KEYS = new Set<string>(BRANCH_POS_KEYS);
/** The keys whose value is an object, compared as a whole. */
const OBJECT_KEYS = new Set<string>(['receiptTemplates']);
const isPlainObject = (v: unknown): v is Record<string, unknown> =>
  !!v && typeof v === 'object' && !Array.isArray(v);
const isValue = (k: string, v: unknown): v is BranchPosValue =>
  OBJECT_KEYS.has(k) ? isPlainObject(v) : typeof v === 'string' || typeof v === 'boolean';

/** JSON with object keys in a fixed order, so two equal objects compare equal. */
function canonical(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonical).join(',')}]`;
  if (isPlainObject(v)) {
    return `{${Object.keys(v).sort().filter((k) => v[k] !== undefined).map((k) => `${JSON.stringify(k)}:${canonical(v[k])}`).join(',')}}`;
  }
  return JSON.stringify(v ?? null);
}
const same = (a: unknown, b: unknown) => a === b || (isPlainObject(a) && isPlainObject(b) && canonical(a) === canonical(b));

/** Only the per-branch keys of an object, and only real values. */
export function pickBranchPos(source: unknown): BranchPosValues {
  const out: BranchPosValues = {};
  if (!source || typeof source !== 'object') return out;
  for (const [k, v] of Object.entries(source as Record<string, unknown>)) {
    if (KEYS.has(k) && isValue(k, v)) out[k as BranchPosKey] = v;
  }
  return out;
}

/**
 * What a branch should hold after `patch` is saved for it: its current
 * exceptions, with every patched key either set (it differs from the store) or
 * dropped (it is the store's value again).
 */
export function nextBranchPos(
  store: Record<string, unknown>,
  current: unknown,
  patch: unknown,
): BranchPosValues {
  const next = pickBranchPos(current);
  for (const [k, v] of Object.entries(pickBranchPos(patch))) {
    if (same(store[k], v)) delete next[k as BranchPosKey];
    else next[k as BranchPosKey] = v;
  }
  // An exception that the store has since caught up with is no exception.
  for (const k of Object.keys(next)) {
    if (same(store[k], next[k as BranchPosKey])) delete next[k as BranchPosKey];
  }
  return next;
}

/**
 * The store's settings as one branch's till should see them, plus what the
 * settings page needs to show the difference: which keys the branch set itself
 * and what the store holds for each (null when the store never set it).
 */
export function applyBranchPos<T extends Record<string, unknown>>(
  store: T,
  branchId: string,
  overrides: unknown,
): T & { posBranch: { branchId: string; keys: string[]; store: Record<string, BranchPosValue | null> } } {
  const values = pickBranchPos(overrides);
  const storeValues: Record<string, BranchPosValue | null> = {};
  for (const k of Object.keys(values)) {
    const v = store[k];
    storeValues[k] = isValue(k, v) ? v : null;
  }
  return {
    ...store,
    ...values,
    posBranch: { branchId, keys: Object.keys(values).sort(), store: storeValues },
  };
}
