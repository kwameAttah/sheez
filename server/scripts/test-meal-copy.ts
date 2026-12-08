#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: duplicating a programme, copying people from
 * a past programme, the attendance report on real servings, and sending a QR
 * code to a parent on WhatsApp.
 *
 * Pins:
 *   - Duplicate makes a DRAFT with only the parts asked for, prices starting on
 *     the new start date, and no people
 *   - copying people uses the upload's matching: a class can be renamed on the
 *     way, someone already here is never added twice (twice is a no-op), and a
 *     look-alike waits for a person to say so
 *   - a copied record keeps its parents, QR code, card and photo (its own copy);
 *     the old QR code still works on the old programme, the card follows its
 *     owner and nobody else; NO MONEY MOVES
 *   - the attendance report counts what the serving list recorded
 *   - a prepaid meal card: 16 digits starting with 9 with a Luhn check digit,
 *     minted on first ask, a number staff entered is kept, the printed number
 *     scans, a replaced card stops working, and it can be sent like a QR code
 *   - a QR code goes to the main parent from the store's number, through the
 *     inbox's charged send, and is refused (by code) when WhatsApp is not
 *     connected, there is no parent, or today's limit is used up
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-copy.ts'
 */
process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { encrypt } from '../src/lib/encryption.js';
import { formatCardNumber, luhnValid, mintCardNumber } from '../src/lib/meal-checkin.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { mealAttendanceService as att } from '../src/services/meal-attendance.service.js';
import { mealCheckInService as ci } from '../src/services/meal-checkin.service.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as svc } from '../src/services/meal-serving.service.js';
import { waapiService } from '../src/services/waapi.service.js';
import { setInboxStorageForTests } from '../src/services/whatsapp-inbox.service.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error('Refusing to run: this test writes data and is emulator-only.');
  process.exit(1);
}

const T = 'test-meal-copy';
const FEATURE_ID = 'test-meal-copy-feature';
const ACTOR = { id: 'u1', name: 'Akosua' };
const MON = '2027-01-11';
const TUE = '2027-01-12';
const WED = '2027-01-13';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const inT = <X>(fn: () => Promise<X>) => tenantStorage.run({ tenantId: T, tenantSlug: '' }, fn);
async function refused(fn: () => Promise<unknown>) {
  try { await fn(); return { status: 0, code: undefined as string | undefined, message: '' }; }
  catch (e: any) { return { status: (e.statusCode ?? -1) as number, code: e.code as string | undefined, message: String(e.message) }; }
}

const files = new Map<string, Buffer>();
setInboxStorageForTests({ save: async (path, data) => void files.set(path, data), read: async (path) => files.get(path)! });
const sent: Array<{ chatId: string; mediaName?: string; caption?: string }> = [];
(waapiService as any).sendMedia = async (i: any) => {
  sent.push({ chatId: i.chatId, mediaName: i.mediaName, caption: i.caption });
  return { success: true, messageId: `true_${i.chatId}_M${sent.length}` };
};
const PNG = Buffer.from('89504e470d0a1a0a0000000d49484452', 'hex');

async function run() {
  const db = appDb();
  await db.collection('platform_features').doc(FEATURE_ID).set({
    key: 'meal_programmes', name: 'Meal programmes', description: 'test', group: 'OPERATIONS', isDefault: false, sortOrder: 77,
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  await db.collection('tenant_features').doc(`${T}__${FEATURE_ID}`).set({ tenantId: T, platformFeatureId: FEATURE_ID, enabled: true, enabledBy: 'TEST', updatedAt: FieldValue.serverTimestamp() });
  await db.collection('tenants').doc(T).set({ name: 'Copy test', status: 'ACTIVE' }, { merge: true });
  await db.collection('tenants').doc(T).collection('settings').doc('store').set({ name: 'Sheez Test Cafe' }, { merge: true });
  await db.collection('platform_config').doc('singleton').set(
    { waapiConfig: JSON.stringify({ isEnabled: true, apiToken: encrypt('tok'), resellPrice: 0.1, baseCost: 0 }) },
    { merge: true },
  );

  // ── A term with people, money, a code, a card and a photo ───────────────
  const school = await inT(() => reg.saveInstitution(null, { name: 'Sunrise Montessori', type: 'SCHOOL' }));
  const term3 = await inT(() => reg.createProgramme(school.id, {
    name: 'Term 3 Lunch', startDate: MON, weekdays: [1, 2, 3, 4, 5, 6],
    slots: [{ name: 'Lunch', priceCents: 2500 }], dormantAfterDays: 21, billingInterval: 'MONTH',
    dishes: [{ name: 'Jollof' }, { name: 'Banku' }],
  }));
  await inT(() => reg.commitImport(term3.id, {
    rows: [
      { row: 2, name: 'Ama Owusu', group: 'Basic 2', guardianName: 'Mrs Owusu', guardianPhone: '0241000001', secondPhone: '0201000001' },
      { row: 3, name: 'Kojo Owusu', group: 'Basic 4', guardianName: 'Mrs Owusu', guardianPhone: '0241000001' },
      { row: 4, name: 'Efua Mensah', group: 'Basic 2', externalId: 'SM-17', guardianName: 'Mr Mensah', guardianPhone: '0241000003' },
      { row: 5, name: 'Yaw Boateng', group: 'Basic 6', guardianName: 'Mrs Boateng', guardianPhone: '0241000004' },
      { row: 6, name: 'Akua Nyarko', group: 'Basic 4', guardianName: 'Mr Nyarko', guardianPhone: '0241000005' },
    ],
  }, ACTOR));
  await inT(() => reg.activate(term3.id, ACTOR));
  const oldList = (await inT(() => reg.listMembers(term3.id))).items;
  const oldId = (n: string) => oldList.find((m) => m.name === n)!.id;
  const lunch3 = term3.slots[0].id;
  const codes = await inT(() => ci.qrCodes(term3.id));
  const amaCode = codes.find((c) => c.name === 'Ama Owusu')!.code;
  await inT(() => ci.setIdentity(oldId('Ama Owusu'), { cardNumber: 'CARD-0001' }));
  await inT(() => ci.setIdentity(oldId('Kojo Owusu'), { cardNumber: 'CARD-0002' }));
  await inT(() => ci.setPhoto(oldId('Efua Mensah'), { buffer: Buffer.from('jpeg-bytes'), mimetype: 'image/jpeg' }));
  await inT(() => svc.setOpeningBalance(oldId('Ama Owusu'), { advanceCents: 10000, arrearsCents: 0, reason: 'Paid ahead' } as any, ACTOR));
  for (const [d, names] of [[MON, ['Ama Owusu', 'Kojo Owusu', 'Efua Mensah', 'Yaw Boateng', 'Akua Nyarko']], [TUE, ['Ama Owusu', 'Efua Mensah']]] as const) {
    for (const n of names) await inT(() => svc.serve({ programmeId: term3.id, memberId: oldId(n), date: d, slotId: lunch3 }, ACTOR, { today: WED }));
  }

  console.log('\nThe attendance report');
  const rep: any = await inT(() => att.report(term3.id, { from: MON, to: WED }, { today: WED }));
  check('Monday everyone, Tuesday two of five', rep.days[0].served === 5 && rep.days[1].served === 2 && rep.days[1].missed === 3, JSON.stringify(rep.days));
  check('today with nothing served does not count', rep.days[2].kind === 'NOT_YET' && rep.totals.expected === 10 && rep.totals.rate === 70, JSON.stringify(rep.totals));
  check('per person, with register marks', rep.people.find((p: any) => p.name === 'Kojo Owusu').marks === 'YN ', JSON.stringify(rep.people[0]));
  check('one meal of several can be asked for', (await inT(() => att.report(term3.id, { from: MON, to: TUE, slotId: lunch3 }, { today: WED })) as any).totals.served === 7);
  check('a meal not on the programme is refused', (await refused(() => inT(() => att.report(term3.id, { from: MON, to: TUE, slotId: 'nope' })))).status === 400);
  check('more than a year is refused', (await refused(() => inT(() => att.report(term3.id, { from: '2026-01-01', to: '2027-02-01' })))).status === 400);
  const efuaTue = (await db.collection('tenants').doc(T).collection('mp_servings').where('memberId', '==', oldId('Efua Mensah')).get()).docs.find((d) => (d.data() as any).date === TUE)!.id;
  await inT(() => svc.reverse(efuaTue, 'Wrong child', ACTOR));
  const b4: any = await inT(() => att.report(term3.id, { from: MON, to: TUE, group: 'basic 4' }, { today: WED }));
  check('one class: only its people; a day counts when anyone ate; all classes still listed', b4.people.length === 2 && b4.totals.expected === 4 && b4.totals.served === 2 && b4.totals.countedDays === 2 && b4.allGroups.join(',') === 'Basic 2,Basic 4,Basic 6', JSON.stringify(b4.totals));
  check('a reversed meal was not eaten', ((await inT(() => att.report(term3.id, { from: MON, to: TUE }, { today: WED }))) as any).totals.served === 6);

  console.log('\nDuplicate');
  const dup = await inT(() => reg.duplicateProgramme(term3.id, { name: 'Term 1 Lunch 2027', startDate: '2027-04-26', endDate: '2027-07-23' }));
  check('a draft, named, with the new dates', dup.status === 'DRAFT' && dup.name === 'Term 1 Lunch 2027' && dup.startDate === '2027-04-26' && dup.endDate === '2027-07-23');
  check('days, meals, rules and dishes came across', JSON.stringify(dup.weekdays) === '[1,2,3,4,5,6]' && dup.slots[0].name === 'Lunch' && dup.billingInterval === 'MONTH' && dup.dormantAfterDays === 21 && dup.dishes.map((d: any) => d.name).join(',') === 'Jollof,Banku');
  check('the price starts on the new start date', dup.slots[0].prices.length === 1 && dup.slots[0].prices[0].effectiveFrom === '2027-04-26' && dup.slots[0].prices[0].priceCents === 2500);
  check('a new slot id, so the old serving history stays with the old one', dup.slots[0].id !== lunch3);
  check('nobody came across, and it says where it came from', (dup as any).checklist.activeMembers === 0 && (dup as any).copiedFromName === 'Term 3 Lunch');
  const bare = await inT(() => reg.duplicateProgramme(term3.id, { name: 'Holiday club', startDate: '2027-08-02', copy: { days: false, meals: false, rules: false, dishes: false } }));
  check('parts left out start from the defaults', JSON.stringify(bare.weekdays) === '[1,2,3,4,5]' && bare.slots.length === 0 && bare.billingInterval === 'TERM' && bare.dishes.length === 0);
  check('a bad date is refused', (await refused(() => inT(() => reg.duplicateProgramme(term3.id, { name: 'X', startDate: '2027-05-01', endDate: '2027-04-01' })))).status === 400);

  console.log('\nCopying people from the past term');
  check('a programme cannot copy from itself', (await refused(() => inT(() => reg.previewCopy(term3.id, { fromProgrammeId: term3.id })))).status === 400);
  // Someone typed in by hand who looks like Yaw: a misspelt name in the class he is moving to.
  await inT(() => reg.addMember(dup.id, { name: 'Yaw Boatang', group: 'JHS 1', guardianPhone: '0241999999' }, ACTOR));
  const groupMap = { 'basic 2': 'Basic 3', 'Basic 4': 'Basic 5', 'Basic 6': 'JHS 1' };
  const pre: any = await inT(() => reg.previewCopy(dup.id, { fromProgrammeId: term3.id, groupMap }));
  check('every active person is offered, by class', pre.rows.length === 5 && pre.groups.map((g: any) => `${g.group}:${g.count}`).join(',') === 'Basic 2:2,Basic 4:2,Basic 6:1', JSON.stringify(pre.groups));
  const row = (n: string) => pre.rows.find((r: any) => r.name === n);
  check('classes renamed on the way (any capitals)', row('Ama Owusu').group === 'Basic 3' && row('Ama Owusu').fromGroup === 'Basic 2' && row('Kojo Owusu').group === 'Basic 5');
  check('the look-alike is a question, not a match', row('Yaw Boateng').kind === 'MAYBE' && row('Yaw Boateng').match?.name === 'Yaw Boatang', JSON.stringify(row('Yaw Boateng')));
  check('the rest are new, with what they carry', row('Ama Owusu').kind === 'NEW' && row('Ama Owusu').hasCode && row('Efua Mensah').hasPhoto && row('Ama Owusu').guardianPhone === '+233241000001');

  const pick = pre.rows.filter((r: any) => r.name !== 'Akua Nyarko').map((r: any) => r.sourceMemberId);
  const res: any = await inT(() => reg.copyMembers(dup.id, { fromProgrammeId: term3.id, memberIds: pick, groupMap }, ACTOR, { copyPhoto: (ph, pid, mid) => ci.copyPhoto(ph, pid, mid) }));
  check('copied the ticked new ones; the look-alike waits', res.created === 3 && res.skipped === 1 && res.alreadyHere === 0 && res.photos === 1, JSON.stringify(res));
  const confirmYaw: any = await inT(() => reg.copyMembers(dup.id, { fromProgrammeId: term3.id, memberIds: [oldId('Yaw Boateng')], groupMap, confirmed: [oldId('Yaw Boateng')] }, ACTOR));
  check('a look-alike comes across once someone says it is a different person', confirmYaw.created === 1);
  const again: any = await inT(() => reg.copyMembers(dup.id, { fromProgrammeId: term3.id, memberIds: pick, groupMap }, ACTOR));
  check('copying the same people again adds nobody', again.created === 0 && again.alreadyHere === 4, JSON.stringify(again));
  check('nobody ticked is refused', (await refused(() => inT(() => reg.copyMembers(dup.id, { fromProgrammeId: term3.id, memberIds: [] }, ACTOR)))).status === 400);

  const newList = (await inT(() => reg.listMembers(dup.id))).items;
  const ama = newList.find((m) => m.name === 'Ama Owusu')!;
  check('Akua was left behind', !newList.some((m) => m.name === 'Akua Nyarko'));
  check('both parents came across, main first', ama.group === 'Basic 3' && ama.guardians.length === 2 && ama.guardians.find((g) => g.primary)!.phone === '+233241000001');
  check('the school number came across', newList.find((m) => m.name === 'Efua Mensah')!.externalId === 'SM-17');
  const amaDoc = (await db.collection('tenants').doc(T).collection('mp_members').doc(ama.id).get()).data() as any;
  const amaOld = (await db.collection('tenants').doc(T).collection('mp_members').doc(oldId('Ama Owusu')).get()).data() as any;
  check('the QR code and the card came across', amaDoc.checkInCode === amaCode && amaDoc.cardKey === amaOld.cardKey);
  check('both records are the same person', amaDoc.personId === oldId('Ama Owusu') && amaOld.personId === oldId('Ama Owusu'));
  const efuaNew = newList.find((m) => m.name === 'Efua Mensah')!;
  const efuaDoc = (await db.collection('tenants').doc(T).collection('mp_members').doc(efuaNew.id).get()).data() as any;
  const efuaOld = (await db.collection('tenants').doc(T).collection('mp_members').doc(oldId('Efua Mensah')).get()).data() as any;
  check('the photo is its own copy', efuaDoc.photo.path !== efuaOld.photo.path && files.get(efuaDoc.photo.path)?.toString() === 'jpeg-bytes');
  const parent: any = await inT(() => reg.guardianByPhone('0241000001'));
  check('the parent now sees both terms', parent.wards.filter((w: any) => w.name === 'Ama Owusu').length === 2);
  const balNew = await db.collection('tenants').doc(T).collection('mp_balances').doc(ama.id).get();
  const balOld = await db.collection('tenants').doc(T).collection('mp_balances').doc(oldId('Ama Owusu')).get();
  check('no money moved: the credit stays on Term 3', !balNew.exists && (balOld.data() as any).advanceCents > 0);
  const hist: any[] = await inT(() => reg.listImports(dup.id));
  check('the upload history says where they came from', hist.some((h) => h.filename === 'Copied from Sunrise Montessori · Term 3 Lunch' && h.created === 3));

  console.log('\nCodes and cards after the copy');
  check('the card follows its owner to the new term', (await refused(() => inT(() => ci.setIdentity(ama.id, { cardNumber: 'CARD-0001' })))).status === 0);
  check('...and nobody else', (await refused(() => inT(() => ci.setIdentity(efuaNew.id, { cardNumber: 'CARD-0001' })))).code === 'CODE_IN_USE');
  const oldScan: any = await inT(() => ci.checkInByCode(term3.id, { code: amaCode, date: WED, slotId: lunch3 }, ACTOR, { today: WED }));
  check('the printed code still works on the old term', oldScan.memberId === oldId('Ama Owusu'));
  check('the copied codes are in the new term\'s list', (await inT(() => ci.qrCodes(dup.id))).find((c) => c.name === 'Ama Owusu')!.code === amaCode);

  console.log('\nSending a QR code to a parent');
  const st0: any = await inT(() => ci.whatsappStatus());
  check('not connected, says so', st0.connected === false);
  const r0 = await refused(() => inT(() => ci.sendQrToParent(oldId('Kojo Owusu'), { buffer: PNG, mimetype: 'image/png' }, ACTOR)));
  check('refused with a code while WhatsApp is not connected', r0.code === 'WHATSAPP_NOT_CONNECTED', JSON.stringify(r0));
  await db.collection('tenants').doc(T).collection('sms_config').doc('config').set({
    whatsappEnabled: true, waapiInstanceId: 'inst-copy', waapiStatus: 'CONNECTED', waapiConnectedNumber: '233500000000',
    waapiConnectedAt: Timestamp.fromMillis(Date.now() - 40 * 86_400_000), whatsappQuietHours: { start: 0, end: 0 },
  }, { merge: true });
  await db.collection('tenants').doc(T).collection('sms_wallet').doc('wallet').set({
    balanceCents: 1000, totalTopUpsCents: 1000, totalSpentCents: 0, totalMessages: 0,
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  const st1: any = await inT(() => ci.whatsappStatus());
  check('connected, with today\'s allowance', st1.connected && st1.withinHours && st1.remainingToday > 0 && st1.priceCents === 10, JSON.stringify(st1));
  const s1: any = await inT(() => ci.sendQrToParent(oldId('Kojo Owusu'), { buffer: PNG, mimetype: 'image/png' }, ACTOR));
  check('sent to the main parent', s1.sentTo === '+233241000001' && sent.length === 1 && sent[0].chatId === '233241000001@c.us', JSON.stringify(sent));
  check('the caption names the child, class, school and shop', /Kojo Owusu's meal code for Term 3 Lunch at Sunrise Montessori \(Basic 4\)\. Show it at the Sheez Test Cafe counter/.test(sent[0].caption ?? ''), sent[0].caption);
  check('the picture is named for the child', sent[0].mediaName?.endsWith('Kojo-Owusu-meal-code.png') === true, sent[0].mediaName);
  const kojoCode = (await inT(() => ci.qrCodes(term3.id))).find((c) => c.name === 'Kojo Owusu')!;
  check('the list shows it was sent, and to whom', kojoCode.sentAt !== null && kojoCode.sentTo === '+233241000001' && kojoCode.parentName === 'Mrs Owusu');
  const log = await db.collection('tenants').doc(T).collection('sms_messages').where('source', '==', 'MEAL_QR').get();
  check('charged and logged like any WhatsApp message', log.size === 1 && (log.docs[0].data() as any).status === 'SENT' && (log.docs[0].data() as any).chargedAmountCents === 10);
  const chat = await db.collection('tenants').doc(T).collection('wa_chats').doc('233241000001').get();
  check('it is in the Chat thread with that parent', chat.exists, JSON.stringify((await db.collection('tenants').doc(T).collection('wa_chats').get()).docs.map((d) => d.id)));
  await inT(() => ci.replaceQrCode(oldId('Kojo Owusu')));
  check('a replaced code reads as not sent', (await inT(() => ci.qrCodes(term3.id))).find((c) => c.name === 'Kojo Owusu')!.sentAt === null);
  check('a picture that is not a PNG is refused', (await refused(() => inT(() => ci.sendQrToParent(oldId('Efua Mensah'), { buffer: PNG, mimetype: 'image/jpeg' }, ACTOR)))).status === 400);
  await inT(() => reg.updateMember(oldId('Yaw Boateng'), { guardians: [] }));
  check('nobody to send to: refused with a code', (await refused(() => inT(() => ci.sendQrToParent(oldId('Yaw Boateng'), { buffer: PNG, mimetype: 'image/png' }, ACTOR)))).code === 'NO_PARENT_PHONE');
  await db.collection('tenants').doc(T).collection('sms_config').doc('config').set({ whatsappDailyCapOverride: 1 }, { merge: true });
  const capped = await refused(() => inT(() => ci.sendQrToParent(oldId('Efua Mensah'), { buffer: PNG, mimetype: 'image/png' }, ACTOR)));
  check('today\'s limit used up: refused with a code, nothing sent or charged', capped.code === 'WHATSAPP_DAILY_LIMIT' && sent.length === 1, JSON.stringify(capped));
  await db.collection('tenants').doc(T).collection('sms_config').doc('config').set({ whatsappDailyCapOverride: null }, { merge: true });

  console.log('\nPrepaid meal cards');
  check('the textbook Luhn number checks out', luhnValid('79927398713') && !luhnValid('79927398710'));
  const minted = mintCardNumber(new Uint8Array([3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9, 3]));
  check('a card number: 16 digits, starts with 9, check digit right', /^9\d{15}$/.test(minted) && luhnValid(minted), minted);
  check('one digit typed wrong is caught', !luhnValid(minted.slice(0, 5) + ((Number(minted[5]) + 1) % 10) + minted.slice(6)));
  check('shown in groups of four', formatCardNumber('9012345678901234') === '9012 3456 7890 1234');
  const cards: any[] = await inT(() => ci.cards(term3.id));
  const card = (n: string) => cards.find((c) => c.name === n);
  check('everyone active has a card', cards.length === 5 && cards.every((c) => c.cardKey && c.code));
  check('a number staff entered is kept, and says so', card('Ama Owusu').cardKey === 'CARD0001' && card('Ama Owusu').minted === false);
  check('the rest are new 16-digit cards', /^9\d{15}$/.test(card('Efua Mensah').cardKey) && card('Efua Mensah').minted === true && card('Efua Mensah').code === formatCardNumber(card('Efua Mensah').cardKey));
  const again2: any[] = await inT(() => ci.cards(term3.id));
  check('asking again gives the same numbers', again2.find((c) => c.name === 'Efua Mensah').cardKey === card('Efua Mensah').cardKey);
  const efuaCard = card('Efua Mensah');
  const scan: any = await inT(() => ci.checkInByCode(term3.id, { code: efuaCard.code, date: WED, slotId: lunch3 }, ACTOR, { today: WED }));
  check('the printed number scans, spaces and all', scan.memberId === oldId('Efua Mensah'));
  const reg3: any = await inT(() => svc.register(term3.id, WED, lunch3));
  check('the serving list carries it, so a device matches it offline', reg3.rows.find((r: any) => r.memberId === oldId('Efua Mensah')).codes.includes(efuaCard.cardKey));
  const rep2: any = await inT(() => ci.replaceCard(oldId('Akua Nyarko')));
  const akuaOld = card('Akua Nyarko').cardKey;
  check('a lost card gets a new number', rep2.cardNumber !== card('Akua Nyarko').code);
  check('...and the old card stops working', (await refused(() => inT(() => ci.checkInByCode(term3.id, { code: akuaOld, date: WED, slotId: lunch3 }, ACTOR, { today: WED })))).code === 'UNKNOWN_CODE');
  const s2: any = await inT(() => ci.sendCardToParent(oldId('Efua Mensah'), { buffer: PNG, mimetype: 'image/png' }, ACTOR));
  const last = sent[sent.length - 1];
  check('a card goes to the main parent', s2.sentTo === '+233241000003' && last.mediaName?.endsWith('Efua-Mensah-meal-card.png') === true, JSON.stringify(last));
  check('its caption gives the card number', (last.caption ?? '').includes(`card number ${efuaCard.code}`) && /prepaid meal card for Term 3 Lunch/.test(last.caption ?? ''), last.caption);
  check('the card list shows it sent; the QR list does not', (await inT(() => ci.cards(term3.id))).find((c: any) => c.name === 'Efua Mensah').sentAt !== null
    && (await inT(() => ci.qrCodes(term3.id))).find((c) => c.name === 'Efua Mensah')!.sentAt === null);
  check('logged as a meal card', (await db.collection('tenants').doc(T).collection('sms_messages').where('source', '==', 'MEAL_CARD').get()).size === 1);
  await inT(() => ci.setIdentity(oldId('Efua Mensah'), { cardNumber: 'TAP-7781' }));
  check('a card number typed in later is marked as entered by staff', (await inT(() => ci.cards(term3.id))).find((c: any) => c.name === 'Efua Mensah').minted === false);

  console.log('\nThe Parents page');
  const pv: any = await inT(() => reg.parents());
  const mrs = pv.parents.find((p: any) => p.phone === '+233241000001');
  check('Mrs Owusu is one parent: both children, in both terms, as main parent',
    mrs?.name === 'Mrs Owusu' && mrs.children.length === 4 && mrs.children.filter((c: any) => c.name === 'Ama Owusu').length === 2
    && mrs.children.every((c: any) => c.isMain), JSON.stringify(mrs?.children?.map((c: any) => `${c.name}/${c.programmeName}`)));
  const secondNo = pv.parents.find((p: any) => p.phone === '+233201000001');
  check('the second number is a parent too, marked second', secondNo?.children.length === 2 && secondNo.children.every((c: any) => !c.isMain && c.name === 'Ama Owusu'));
  const amaT3 = mrs.children.find((c: any) => c.id === oldId('Ama Owusu'));
  check('each child carries its own money: the credit is on Term 3 only',
    amaT3.advanceCents > 0 && mrs.children.find((c: any) => c.id === ama.id).advanceCents === 0);
  check('the programme comes with each child', amaT3.programmeName === 'Term 3 Lunch' && amaT3.institutionName === 'Sunrise Montessori');
  check('Yaw, whose numbers were removed, is listed with no parent number', pv.noParent.some((c: any) => c.id === oldId('Yaw Boateng')));
  const mrsB = pv.parents.find((p: any) => p.phone === '+233241000004');
  check('his mother still has his copy in the new term', mrsB?.children.length === 1 && mrsB.children[0].programmeId === dup.id);
}

async function wipe() {
  const db = appDb();
  await db.recursiveDelete(db.collection('tenants').doc(T));
  await db.collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});
  await db.collection('tenant_features').doc(`${T}__${FEATURE_ID}`).delete().catch(() => {});
}

run()
  .catch((e) => { fail++; console.error(e); })
  .finally(async () => {
    await wipe().catch(() => {});
    console.log(`\n${pass} passed, ${fail} failed`);
    process.exit(fail ? 1 : 0);
  });
