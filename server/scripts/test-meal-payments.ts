#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL PROGRAMMES, step 4 (money in).
 * Figures follow the finance review's tests (a GHS 25 lunch).
 *
 * Pins:
 *   - a slip from a known guardian becomes a claim by itself; one from a
 *     stranger does not, until staff add it; a replay adds nothing
 *   - UAT-09: a claim changes no balance
 *   - UAT-08: one verified payment split unequally across siblings, to the
 *     pesewa; a mismatch is refused
 *   - a payment reference can be verified once, however it is typed
 *   - UAT-10: paying off what is owed clears it and adds no advance
 *   - UAT-22: a guardian's statement holds only their own children
 *   - UAT-13: a transfer moves credit between siblings, total unchanged, and
 *     needs a second person
 *   - UAT-12: a refund's approval sets the money aside but pays nothing; only
 *     an approved refund can be paid out
 *   - a bounced payment: advance already eaten becomes money owed
 *   - balances always equal the sum of their movements
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-payments.ts'
 */
process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as serving } from '../src/services/meal-serving.service.js';
import { mealPaymentsService as pay } from '../src/services/meal-payments.service.js';
import { setInboxStorageForTests, whatsappInboxService } from '../src/services/whatsapp-inbox.service.js';

const T = 'test-meal-payments';
const FEATURES = [
  ['test-feature-mp-inbox', 'whatsapp_inbox'],
  ['test-feature-mp-meals', 'meal_programmes'],
] as const;
const ACCOUNTANT = { id: 'u-acc', name: 'Esi (accounts)' };
const OWNER = { id: 'u-own', name: 'Mrs Sheez' };
const MON = '2026-11-09';
const TUE = '2026-11-10';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}
const inT = <X>(fn: () => Promise<X>) => tenantStorage.run({ tenantId: T, tenantSlug: '' }, fn);
async function refused(fn: () => Promise<unknown>) {
  try {
    await fn();
    return { status: 0, code: undefined as string | undefined, message: '' };
  } catch (e: any) {
    return { status: (e.statusCode ?? -1) as number, code: e.code as string | undefined, message: String(e.message) };
  }
}
const bal = async (memberId: string) => {
  const d = (await appDb().collection('tenants').doc(T).collection('mp_balances').doc(memberId).get()).data() ?? {};
  return { advance: Number(d.advanceCents ?? 0), owes: Number(d.arrearsCents ?? 0), held: Number(d.refundHeldCents ?? 0) };
};

const files = new Map<string, Buffer>();
setInboxStorageForTests({
  async save(p, d) {
    files.set(p, d);
  },
  async read(p) {
    return files.get(p)!;
  },
});

let n = 0;
function slip(from: string, body: string, withFile = true, id?: string) {
  const mid = id ?? `false_${from}_SLIP${++n}`;
  return {
    event: 'message',
    instanceId: 'inst-mp',
    data: {
      message: { id: { _serialized: mid }, from, body, type: withFile ? 'image' : 'chat', timestamp: Math.floor(Date.now() / 1000), fromMe: false, hasMedia: withFile, _data: { notifyName: 'Sender' } },
      ...(withFile ? { media: { mimetype: 'image/jpeg', data: Buffer.from('slip-bytes').toString('base64'), filename: 'slip.jpg' } } : {}),
    },
  };
}

async function seed() {
  const db = appDb();
  for (const [fid, key] of FEATURES) {
    await db.collection('platform_features').doc(fid).set({ key, name: key, description: 'test', group: 'ORDERING', isDefault: false, sortOrder: 80, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    await db.collection('tenant_features').doc(`${T}__${fid}`).set({ tenantId: T, platformFeatureId: fid, enabled: true, enabledBy: 'TEST', updatedAt: FieldValue.serverTimestamp() });
  }
  const t = db.collection('tenants').doc(T);
  await t.set({ name: T, status: 'ACTIVE' });
  await t.collection('sms_config').doc('config').set({ whatsappEnabled: true, waapiInstanceId: 'inst-mp', waapiStatus: 'CONNECTED' });
  // Two owners: there IS a second person who could approve.
  await t.collection('users').doc(ACCOUNTANT.id).set({ name: ACCOUNTANT.name, role: 'OWNER', isActive: true });
  await t.collection('users').doc(OWNER.id).set({ name: OWNER.name, role: 'OWNER', isActive: true });
}

async function wipe() {
  const db = appDb();
  await db.recursiveDelete(db.collection('tenants').doc(T));
  for (const [fid] of FEATURES) {
    await db.collection('platform_features').doc(fid).delete().catch(() => {});
    await db.collection('tenant_features').doc(`${T}__${fid}`).delete().catch(() => {});
  }
}

async function run() {
  const school = await inT(() => reg.saveInstitution(null, { name: 'Bright Future School', type: 'SCHOOL' }));
  let p = await inT(() => reg.createProgramme(school.id, { name: 'Term 1', startDate: MON, slots: [{ name: 'Lunch', priceCents: 2500 }] }));
  const lunch = p.slots[0].id;
  await inT(() => reg.commitImport(p.id, {
    rows: [
      { row: 2, name: 'Ama Owusu', group: 'Class 4', guardianName: 'Abena Owusu', guardianPhone: '0241234567' },
      { row: 3, name: 'Kojo Owusu', group: 'Class 2', guardianName: 'Abena Owusu', guardianPhone: '0241234567' },
      { row: 4, name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' },
    ],
  }, OWNER));
  p = await inT(() => reg.activate(p.id, OWNER));
  const list = (await inT(() => reg.listMembers(p.id))).items;
  const id = (name: string) => list.find((m) => m.name === name)!.id;
  const ama = id('Ama Owusu');
  const kojo = id('Kojo Owusu');
  const efua = id('Efua Mensah');
  const serve = (memberId: string, date = MON) => inT(() => serving.serve({ programmeId: p.id, memberId, date, slotId: lunch }, OWNER, { today: TUE }));

  console.log('\nA slip becomes a claim');
  await whatsappInboxService.ingestWebhook('inst-mp', slip('233241234567@c.us', 'For Ama and Kojo', true, 'false_233241234567@c.us_ONE'));
  let claims = await inT(() => pay.listClaims({ status: 'OPEN' }));
  check('a photo from a known guardian is on the list by itself', claims.items.length === 1 && claims.items[0].status === 'RECEIVED');
  const c1 = claims.items[0];
  check('with who sent it, their note and their children', c1.guardianName === 'Abena Owusu' && c1.note === 'For Ama and Kojo' && c1.candidates.length === 2);
  await whatsappInboxService.ingestWebhook('inst-mp', slip('233241234567@c.us', 'For Ama and Kojo', true, 'false_233241234567@c.us_ONE'));
  check('the same message again adds nothing', (await inT(() => pay.listClaims())).items.length === 1);
  await whatsappInboxService.ingestWebhook('inst-mp', slip('233241234567@c.us', 'Good morning', false));
  check('a text with no attachment is not a claim', (await inT(() => pay.listClaims())).items.length === 1);
  await whatsappInboxService.ingestWebhook('inst-mp', slip('233555000111@c.us', 'paid', true, 'false_233555000111@c.us_STRANGER'));
  check('a photo from a stranger is not a claim by itself', (await inT(() => pay.listClaims())).items.length === 1);
  const info = await inT(() => whatsappInboxService.attachmentInfo('233555000111', 'false_233555000111@c.us_STRANGER'));
  const added = await inT(() => pay.claimFromMessage(info, { auto: false }));
  claims = await inT(() => pay.listClaims({ status: 'OPEN' }));
  check('staff can add it by hand, marked as needing a match', added?.created === true && claims.counts.needsReview === 1);
  const stranger = claims.items.find((c) => c.status === 'NEEDS_REVIEW')!;
  check('the slip itself can be read by finance', (await inT(() => pay.claimAttachment(c1.id))).buffer.toString() === 'slip-bytes');
  check('UAT-09: a claim alone changes no balance', (await bal(ama)).advance === 0 && (await bal(kojo)).advance === 0);

  console.log('\nVerifying a payment (UAT-08)');
  const base = { claimId: c1.id, amountCents: 10000, method: 'MOBILE_MONEY' as const, reference: 'Txn 0012-AB 34', paidOn: MON };
  const mismatch = await refused(() => inT(() => pay.verify({ ...base, allocations: [{ memberId: ama, amountCents: 6000 }, { memberId: kojo, amountCents: 3000 }] }, ACCOUNTANT)));
  check('amounts that do not add up are refused', mismatch.code === 'ALLOCATION_MISMATCH');
  check('…and nothing was written', (await bal(ama)).advance === 0);
  check('a MoMo payment needs its reference', (await refused(() => inT(() => pay.verify({ ...base, reference: '', allocations: [{ memberId: ama, amountCents: 10000 }] }, ACCOUNTANT)))).status === 400);
  check('the date cannot be in the future', (await refused(() => inT(() => pay.verify({ ...base, paidOn: '2099-01-01', allocations: [{ memberId: ama, amountCents: 10000 }] }, ACCOUNTANT)))).status === 400);
  check('a child cannot be listed twice', (await refused(() => inT(() => pay.verify({ ...base, allocations: [{ memberId: ama, amountCents: 5000 }, { memberId: ama, amountCents: 5000 }] }, ACCOUNTANT)))).status === 400);

  const r1 = await inT(() => pay.verify({ ...base, allocations: [{ memberId: ama, amountCents: 6000 }, { memberId: kojo, amountCents: 4000 }] }, ACCOUNTANT));
  check('one receipt, two children, unequal amounts', r1.allocations.length === 2 && r1.amountCents === 10000 && r1.number.startsWith('MPR-20261109-'));
  check('GHS 60 to one and GHS 40 to the other, as advance', (await bal(ama)).advance === 6000 && (await bal(kojo)).advance === 4000);
  check('it records who verified it', r1.verifiedBy === 'Esi (accounts)');
  check('the claim is settled and points at the receipt', (await inT(() => pay.getClaim(c1.id))).receiptId === r1.id);
  check('the same claim cannot be verified twice', (await refused(() => inT(() => pay.verify({ ...base, reference: 'OTHER-9999', allocations: [{ memberId: ama, amountCents: 10000 }] }, ACCOUNTANT)))).code === 'CLAIM_ALREADY_VERIFIED');
  const dup = await refused(() => inT(() => pay.verify({ amountCents: 5000, method: 'MOBILE_MONEY', reference: 'txn0012ab34', paidOn: MON, allocations: [{ memberId: efua, amountCents: 5000 }] }, ACCOUNTANT)));
  check('the same reference, typed differently, is refused', dup.code === 'DUPLICATE_REFERENCE' && dup.message.includes(r1.number));
  check('…and the other child got nothing', (await bal(efua)).advance === 0);

  console.log('\nThe worked example (finance review, Appendix C)');
  await serve(ama, MON);
  await serve(ama, TUE);
  await inT(() => serving.serve({ programmeId: p.id, memberId: ama, date: '2026-11-11', slotId: lunch }, OWNER, { today: '2026-11-11' }));
  check('child A: three lunches on GHS 60 → advance 0, owes GHS 15', (await bal(ama)).advance === 0 && (await bal(ama)).owes === 1500);
  check('child B: untouched GHS 40', (await bal(kojo)).advance === 4000 && (await bal(kojo)).owes === 0);
  const r2 = await inT(() => pay.verify({ amountCents: 1500, method: 'CASH', paidOn: TUE, payerName: 'Abena Owusu', allocations: [{ memberId: ama, amountCents: 1500 }] }, ACCOUNTANT));
  check('UAT-10: GHS 15 in cash clears what is owed and adds no advance', (await bal(ama)).owes === 0 && (await bal(ama)).advance === 0 && r2.allocations[0].toArrearsCents === 1500);
  check('cash needs no reference and no claim', r2.claimId === null && r2.reference === '');

  await serve(efua, MON);
  await inT(() => pay.verify({ amountCents: 5000, method: 'BANK_TRANSFER', reference: 'BNK-77881', paidOn: TUE, allocations: [{ memberId: efua, amountCents: 5000, settleArrearsFirst: false }] }, ACCOUNTANT));
  check('told not to settle: what is owed stays, the money is advance', (await bal(efua)).owes === 2500 && (await bal(efua)).advance === 5000);

  console.log('\nClaims that are not money');
  check('a rejection needs a reason', (await refused(() => inT(() => pay.rejectClaim(stranger.id, '', ACCOUNTANT)))).status === 400);
  const rej = await inT(() => pay.rejectClaim(stranger.id, 'Not on the MoMo statement', ACCOUNTANT));
  check('UAT-23: rejected, with the reason and who decided', rej.status === 'REJECTED' && rej.reason === 'Not on the MoMo statement' && rej.decidedBy === 'Esi (accounts)');
  check('a rejected claim cannot then be verified', (await refused(() => inT(() => pay.verify({ claimId: stranger.id, amountCents: 100, method: 'CASH', paidOn: TUE, allocations: [{ memberId: efua, amountCents: 100 }] }, ACCOUNTANT)))).status === 409);
  check('a verified claim cannot be rejected', (await refused(() => inT(() => pay.rejectClaim(c1.id, 'changed my mind', ACCOUNTANT)))).status === 409);
  check('nothing is left open', (await inT(() => pay.listClaims({ status: 'OPEN' }))).items.length === 0);

  console.log('\nStatements (UAT-22)');
  const st = await inT(() => pay.guardianStatement('0241234567'));
  check('a guardian sees their own two children', st.wards.length === 2 && st.wards.every((w) => ['Ama Owusu', 'Kojo Owusu'].includes(w.name)));
  check('…and nobody else\'s', !JSON.stringify(st).includes('Efua'));
  const a = st.wards.find((w) => w.name === 'Ama Owusu')!;
  check('money received, meals collected and what is left are each shown', a.paidCents === 7500 && a.mealsCollected === 3 && a.advanceCents === 0 && a.arrearsCents === 0);
  check('the household total is the two children added', st.totals.advanceCents === 4000);
  check('an unknown number has no statement', (await refused(() => inT(() => pay.guardianStatement('0200000000')))).status === 404);
  const fr = await inT(() => pay.fundingRequests(p.id, { from: '2026-11-16', to: '2026-11-20' }));
  const abena = fr.requests.find((r) => r.phone === '+233241234567')!;
  check('a funding request: five lunches each, less what is already paid ahead', fr.servingDays === 5 && fr.perChildPeriodCents === 12500 && abena.children.find((c: any) => c.name === 'Kojo Owusu').askCents === 8500 && abena.totalCents === 21000);
  check('…and asking changes nothing', (await bal(kojo)).advance === 4000);

  console.log('\nMoving credit between siblings (UAT-13)');
  check('not to a child of another family', (await refused(() => inT(() => pay.requestTransfer({ fromMemberId: kojo, toMemberId: efua, amountCents: 1000, reason: 'help a friend' }, ACCOUNTANT)))).code === 'NOT_SAME_HOUSEHOLD');
  check('not more than is paid ahead', (await refused(() => inT(() => pay.requestTransfer({ fromMemberId: kojo, toMemberId: ama, amountCents: 9000, reason: 'move it' }, ACCOUNTANT)))).code === 'INSUFFICIENT_ADVANCE');
  const tr = await inT(() => pay.requestTransfer({ fromMemberId: kojo, toMemberId: ama, amountCents: 2000, reason: 'Parent asked on WhatsApp' }, ACCOUNTANT));
  check('asking moves nothing', tr.status === 'REQUESTED' && (await bal(kojo)).advance === 4000);
  check('the person who asked cannot approve it', (await refused(() => inT(() => pay.decideTransfer(tr.id, true, ACCOUNTANT)))).code === 'NEEDS_SECOND_PERSON');
  const done = await inT(() => pay.decideTransfer(tr.id, true, OWNER));
  check('a second person approves: GHS 20 moves', done.status === 'APPLIED' && done.decidedBy === 'Mrs Sheez' && (await bal(kojo)).advance === 2000 && (await bal(ama)).advance === 2000);
  check('the household total is unchanged', (await inT(() => pay.guardianStatement('0241234567'))).totals.advanceCents === 4000);
  check('it cannot be decided twice', (await refused(() => inT(() => pay.decideTransfer(tr.id, true, OWNER)))).status === 409);

  console.log('\nRefunds (UAT-12)');
  const rf = await inT(() => pay.requestRefund({ memberId: kojo, amountCents: 2000, reason: 'Leaving the school', payTo: 'MoMo 0241234567' }, ACCOUNTANT));
  check('asking changes nothing', rf.status === 'REQUESTED' && (await bal(kojo)).advance === 2000 && (await bal(kojo)).held === 0);
  check('it cannot be paid out before it is approved', (await refused(() => inT(() => pay.disburseRefund(rf.id, { paidOn: TUE, method: 'MOBILE_MONEY', reference: 'OUT-5521' }, ACCOUNTANT)))).code === 'REFUND_NOT_APPROVED');
  check('the person who asked cannot approve it', (await refused(() => inT(() => pay.decideRefund(rf.id, true, ACCOUNTANT)))).code === 'NEEDS_SECOND_PERSON');
  await inT(() => pay.decideRefund(rf.id, true, OWNER));
  check('approved: the money is set aside, and nothing has been paid', (await bal(kojo)).advance === 0 && (await bal(kojo)).held === 2000);
  await serve(kojo, MON);
  check('money set aside for a refund cannot be eaten', (await bal(kojo)).held === 2000 && (await bal(kojo)).owes === 2500);
  check('paying out needs a reference', (await refused(() => inT(() => pay.disburseRefund(rf.id, { paidOn: TUE, method: 'MOBILE_MONEY' }, ACCOUNTANT)))).status === 400);
  const paidOut = await inT(() => pay.disburseRefund(rf.id, { paidOn: TUE, method: 'MOBILE_MONEY', reference: 'OUT-5521' }, ACCOUNTANT));
  check('paid out: nothing is held any more', paidOut.status === 'DISBURSED' && (await bal(kojo)).held === 0 && paidOut.disbursementReference === 'OUT-5521');
  check('checked against the statement, as the last step', (await inT(() => pay.reconcileRefund(rf.id, OWNER))).status === 'RECONCILED');

  const rf2 = await inT(() => pay.requestRefund({ memberId: efua, amountCents: 3000, reason: 'Overpaid' }, ACCOUNTANT));
  await inT(() => pay.decideRefund(rf2.id, true, OWNER));
  check('an approved refund that is cancelled goes back to the child', (await inT(() => pay.cancelRefund(rf2.id, 'Parent will use it next term', ACCOUNTANT))).status === 'CANCELLED' && (await bal(efua)).advance === 5000 && (await bal(efua)).held === 0);

  // A business of one: nobody else could approve.
  await appDb().collection('tenants').doc(T).collection('users').doc(ACCOUNTANT.id).set({ isActive: false }, { merge: true });
  const solo = await inT(() => pay.requestRefund({ memberId: efua, amountCents: 1000, reason: 'Sole trader case' }, OWNER));
  const soloOk = await inT(() => pay.decideRefund(solo.id, true, OWNER));
  check('with nobody else to ask, self-approval is allowed and flagged', soloOk.status === 'APPROVED' && soloOk.selfApproved === true);
  await inT(() => pay.cancelRefund(solo.id, 'test tidy-up', OWNER));

  console.log('\nA payment that bounced');
  await inT(() => pay.verify({ amountCents: 5000, method: 'MOBILE_MONEY', reference: 'BOUNCE-0001', paidOn: TUE, allocations: [{ memberId: ama, amountCents: 5000 }] }, ACCOUNTANT));
  const before = await bal(ama);
  await inT(() => serving.serve({ programmeId: p.id, memberId: ama, date: '2026-11-12', slotId: lunch }, OWNER, { today: '2026-11-12' }));
  const bounced = (await inT(() => pay.listReceipts())).find((r) => r.reference === 'BOUNCE-0001')!;
  check('a reversal needs a reason', (await refused(() => inT(() => pay.reverseReceipt(bounced.id, '', OWNER)))).status === 400);
  const rev = await inT(() => pay.reverseReceipt(bounced.id, 'MoMo reversed by the network', OWNER));
  const after = await bal(ama);
  check('the receipt stays, marked reversed, with who and why', rev.status === 'REVERSED' && rev.reversedBy === 'Mrs Sheez');
  check('advance already eaten becomes money owed', before.advance === 7000 && after.advance === 0 && after.owes === 500);
  check('reversing it twice does nothing more', (await inT(() => pay.reverseReceipt(bounced.id, 'again please', OWNER))).status === 'REVERSED' && (await bal(ama)).owes === 500);
  check('its reference can be used for the right entry', !!(await inT(() => pay.verify({ amountCents: 500, method: 'MOBILE_MONEY', reference: 'BOUNCE-0001', paidOn: TUE, allocations: [{ memberId: ama, amountCents: 500 }] }, ACCOUNTANT))).id);

  console.log('\nBooks that add up');
  const db = appDb().collection('tenants').doc(T);
  const moves = await db.collection('mp_movements').get();
  const sum = { adv: 0, arr: 0, held: 0 };
  moves.docs.forEach((d) => {
    sum.adv += Number(d.data().advanceDeltaCents ?? 0);
    sum.arr += Number(d.data().arrearsDeltaCents ?? 0);
    sum.held += Number(d.data().heldDeltaCents ?? 0);
  });
  const balDocs = await db.collection('mp_balances').get();
  const held = { adv: 0, arr: 0, held: 0 };
  balDocs.docs.forEach((d) => {
    held.adv += Number(d.data().advanceCents ?? 0);
    held.arr += Number(d.data().arrearsCents ?? 0);
    held.held += Number(d.data().refundHeldCents ?? 0);
  });
  check('every balance equals the sum of its movements', sum.adv === held.adv && sum.arr === held.arr && sum.held === held.held, `${JSON.stringify(sum)} vs ${JSON.stringify(held)}`);
  check('nothing is negative', balDocs.docs.every((d) => Number(d.data().advanceCents ?? 0) >= 0 && Number(d.data().arrearsCents ?? 0) >= 0 && Number(d.data().refundHeldCents ?? 0) >= 0));
  const recs = await inT(() => pay.listReceipts());
  const cashIn = recs.filter((r) => r.status === 'POSTED').reduce((s, r) => s + r.amountCents, 0);
  const servedSnap = await db.collection('mp_servings').where('status', '==', 'ACTIVE').get();
  const earned = servedSnap.docs.reduce((s, d) => s + Number(d.data().priceCents), 0);
  const refunded = 2000;
  check('cash in − refunds paid + owed = meals earned + credit held', cashIn - refunded + held.arr === earned + held.adv + held.held, `cash ${cashIn} owed ${held.arr} earned ${earned} adv ${held.adv}`);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  await wipe();
  await seed();
  try {
    await run();
  } finally {
    await wipe();
  }
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}
main().catch((e) => {
  console.error(e);
  process.exit(1);
});
