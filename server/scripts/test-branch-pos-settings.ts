#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for POS SETTINGS PER BRANCH.
 *
 * Pins:
 *   - the pure rules: a branch holds only what differs from the store
 *   - a single-branch store gets its settings back untouched, and cannot save
 *     branch settings (409)
 *   - a branch nobody edited sees the store's settings
 *   - a branch's own value shows at that branch and nowhere else
 *   - the store's stored settings are never changed by a branch save
 *   - a value set back to the store's stops being an exception
 *   - a later store-wide change reaches a branch for the keys it left alone,
 *     and not for the ones it set itself
 *   - keys that are not POS settings (tax, currency) are refused a place
 *   - reset puts the branch back on the store's settings
 *   - a branch change moves `updatedAt`, so the offline sync resends settings
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-branch-pos-settings.ts'
 */
import { tenantStorage, setBranchContext } from '../src/lib/tenant-context.js';
import { applyBranchPos, nextBranchPos, pickBranchPos } from '../src/lib/branch-pos-settings.js';
import { branchService } from '../src/services/branch.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { branchPosSettingsService as svc } from '../src/services/branch-pos-settings.service.js';
import { syncService } from '../src/services/sync.service.js';

const OFF = 'test-branch-pos-off';
const ON = 'test-branch-pos-on';
let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const actAs = (branchId: string) => setBranchContext({ branchId, branchIds: [], allBranches: true });
const seen = async () => (await svc.forActiveBranch(await settingsService.get())) as any;

function pure() {
  const store = { posShowTableSelect: true, posDefaultOrderType: 'DINE_IN', taxRate: 15 };
  check('only POS keys are kept', Object.keys(pickBranchPos({ posShowTableSelect: false, taxRate: 0, nonsense: 1 })).join() === 'posShowTableSelect');
  check('the coupon switch is a POS key', pickBranchPos({ posShowCoupon: false }).posShowCoupon === false);
  check('a non-value is dropped', Object.keys(pickBranchPos({ posShowTableSelect: null, posItemStyle: 7 })).length === 0);
  const a = nextBranchPos(store, {}, { posShowTableSelect: false, posDefaultOrderType: 'DINE_IN' });
  check('a branch keeps only what differs', JSON.stringify(a) === '{"posShowTableSelect":false}');
  check('set back to the store value, it is dropped', Object.keys(nextBranchPos(store, a, { posShowTableSelect: true })).length === 0);
  check('a key the patch does not mention is kept', nextBranchPos(store, a, { posDefaultOrderType: 'TAKE_AWAY' }).posShowTableSelect === false);
  check('an exception the store caught up with goes', Object.keys(nextBranchPos({ ...store, posShowTableSelect: false }, a, {})).length === 0);
  check('a value the store never set is an exception', nextBranchPos(store, {}, { posItemStyle: 'TILES' }).posItemStyle === 'TILES');
  const tpl = { CUSTOMER: { enabled: true, paperType: 'THERMAL_80', sections: [{ key: 'logo', enabled: true }] } };
  const reordered = { CUSTOMER: { sections: [{ enabled: true, key: 'logo' }], paperType: 'THERMAL_80', enabled: true } };
  check('receipt layouts are kept as a whole', JSON.stringify(nextBranchPos(store, {}, { receiptTemplates: tpl }).receiptTemplates) === JSON.stringify(tpl));
  check('the same layouts as the store are no exception, whatever the key order', Object.keys(nextBranchPos({ ...store, receiptTemplates: tpl }, {}, { receiptTemplates: reordered })).length === 0);
  check('a different layout is', !!nextBranchPos({ ...store, receiptTemplates: tpl }, {}, { receiptTemplates: { CUSTOMER: { ...tpl.CUSTOMER, paperType: 'THERMAL_58' } } }).receiptTemplates);
  check('receipt layouts must be an object', Object.keys(pickBranchPos({ receiptTemplates: 'x' })).length === 0);
  const m = applyBranchPos(store, 'b1', { posShowTableSelect: false, posItemStyle: 'TILES', taxRate: 0 });
  check('laid over the store', m.posShowTableSelect === false && (m as any).posItemStyle === 'TILES' && m.taxRate === 15);
  check('it says which keys and what the store holds', m.posBranch.keys.join() === 'posItemStyle,posShowTableSelect' && m.posBranch.store.posShowTableSelect === true && m.posBranch.store.posItemStyle === null);
}

async function singleBranch() {
  actAs('main');
  const s = await seen();
  check('single branch: settings come back without branch info', s.posBranch === undefined);
  const err = await svc.update({ posShowTableSelect: false }, 'u1').catch((e) => e);
  check('single branch: a branch save is refused (409)', err?.statusCode === 409, String(err?.statusCode));
}

async function multiBranch() {
  const pastry = await branchService.create({ name: 'Pastries', code: 'PAS' });
  await branchService.updateConfig({ multiBranchEnabled: true });
  branchService.invalidateConfigCache();
  const store0 = (await settingsService.get()) as any;

  actAs(pastry.id);
  let s = await seen();
  check('an unedited branch sees the store settings', s.posShowTableSelect === store0.posShowTableSelect && s.posBranch.keys.length === 0 && s.posBranch.branchId === pastry.id);

  const before = s.updatedAt.getTime();
  await new Promise((r) => setTimeout(r, 20));
  s = await svc.update({
    posShowTableSelect: false,
    posDefaultOrderType: 'TAKE_AWAY',
    posItemStyle: 'TILES',
    posShowKitchenNotes: store0.posShowKitchenNotes, // unchanged: must not be kept
    taxRate: 0, // not a POS setting
  }, 'u1') as any;
  check('the branch sees its own values', s.posShowTableSelect === false && s.posDefaultOrderType === 'TAKE_AWAY' && s.posItemStyle === 'TILES');
  check('it holds only the three that differ', s.posBranch.keys.join() === 'posDefaultOrderType,posItemStyle,posShowTableSelect', s.posBranch.keys.join());
  check('a branch change moves updatedAt', (await seen()).updatedAt.getTime() > before);
  const snapshot = (await syncService.getInitialSyncData()) as any;
  check('the offline snapshot holds the branch values', JSON.parse(snapshot.settings[0].value).posShowTableSelect === false);

  const store1 = (await settingsService.get()) as any;
  check('the store itself is unchanged', store1.posShowTableSelect === store0.posShowTableSelect && store1.posDefaultOrderType === store0.posDefaultOrderType && store1.posItemStyle === undefined && store1.taxRate === store0.taxRate);

  actAs('main');
  s = await seen();
  check('the other branch is unchanged', s.posShowTableSelect === store0.posShowTableSelect && s.posBranch.keys.length === 0);

  // A store-wide change: reaches the pastry branch for keys it left alone only.
  await settingsService.update({ posShowKitchenNotes: !store0.posShowKitchenNotes, posDefaultOrderType: 'DELIVERY' } as any);
  actAs(pastry.id);
  s = await seen();
  check('a store-wide change reaches a key the branch left alone', s.posShowKitchenNotes === !store0.posShowKitchenNotes);
  check('and not one the branch set itself', s.posDefaultOrderType === 'TAKE_AWAY' && s.posBranch.store.posDefaultOrderType === 'DELIVERY');

  // The coupon switch: the store never set it, the branch turns it off.
  s = await svc.update({ posShowCoupon: false }, 'u1') as any;
  check('a branch can hide the coupon field', s.posShowCoupon === false && s.posBranch.keys.includes('posShowCoupon'));
  await settingsService.update({ posShowCoupon: false } as any);
  check('the store can save it too', ((await settingsService.get()) as any).posShowCoupon === false);
  await settingsService.update({ posShowCoupon: true } as any);
  s = await svc.update({ posShowCoupon: true }, 'u1') as any;
  check('back to the store value, the exception goes', !s.posBranch.keys.includes('posShowCoupon'));

  s = await svc.update({ posDefaultOrderType: 'DELIVERY' }, 'u1') as any;
  check('set back to the store value, the exception goes', !s.posBranch.keys.includes('posDefaultOrderType') && s.posBranch.keys.length === 2);

  // Receipts: the pastry branch prints on 58mm, the store on 80mm.
  const layouts = { CUSTOMER: { enabled: true, paperType: 'THERMAL_58', fontScale: 'XLARGE' }, KITCHEN: { enabled: false } };
  s = await svc.update({ receiptTemplates: layouts }, 'u1') as any;
  check('a branch can have its own receipt layouts', s.receiptTemplates?.CUSTOMER?.paperType === 'THERMAL_58' && s.posBranch.keys.includes('receiptTemplates') && s.posBranch.store.receiptTemplates === null);
  check('the store keeps its own receipts', ((await settingsService.get()) as any).receiptTemplates === null);
  actAs('main');
  check('the other branch prints as the store does', (await seen()).receiptTemplates === null);
  actAs(pastry.id);

  s = await svc.reset('u1') as any;
  check('reset: the branch follows the store again', s.posBranch.keys.length === 0 && s.posShowTableSelect === store0.posShowTableSelect && s.posItemStyle === undefined);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log('\nPOS settings per branch\n');
  pure();
  await tenantStorage.run({ tenantId: OFF, tenantSlug: OFF }, singleBranch);
  await tenantStorage.run({ tenantId: ON, tenantSlug: ON }, multiBranch);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}
main().catch((err) => { console.error(err); process.exit(1); });
