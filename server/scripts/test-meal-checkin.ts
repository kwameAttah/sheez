#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL CHECK-IN METHODS.
 *
 * Pins:
 *   - the store's method is the name list until it chooses another
 *   - a scanned code is read the same however the reader formats it
 *   - a QR code is random, reused on a second ask, and dead once replaced
 *   - one card belongs to one person across the store
 *   - a scan records the meal by the ordinary serve: one meal a day, the same
 *     balance, and a code from another programme is refused
 *   - the serving list carries each person's codes, so a device can match offline
 *   - a photo is kept privately and can be removed
 *   - a terminal's key is shown once; it records a meal for a person it knows,
 *     says who, and is refused once switched off or with the module off
 *   - a terminal's fingerprints and faces are never on the member record
 *   - the scanner app (BIO_SCANNER) enrolls a face as templates in their own
 *     collection, hands them to a device with the list, follows a person to a
 *     copied record, refuses anything that is not a template, and removes them
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-checkin.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { cleanFaceTemplates, codeKey, findByCode, mintCheckInCode, resolveMethod } from '../src/lib/meal-checkin.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { mealCheckInService as ci } from '../src/services/meal-checkin.service.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as svc } from '../src/services/meal-serving.service.js';
import { setInboxStorageForTests } from '../src/services/whatsapp-inbox.service.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error('Refusing to run: this test writes data and is emulator-only.');
  process.exit(1);
}

const ON = 'test-meal-checkin-on';
const OFF = 'test-meal-checkin-off';
const FEATURE_ID = 'test-meal-checkin-feature';
const ACTOR = { id: 'u1', name: 'Akosua' };
const MON = '2027-01-11';
const TUE = '2027-01-12';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const inT = <X>(t: string, fn: () => Promise<X>) => tenantStorage.run({ tenantId: t, tenantSlug: '' }, fn);
async function refused(fn: () => Promise<unknown>) {
  try { await fn(); return { status: 0, code: undefined as string | undefined }; }
  catch (e: any) { return { status: (e.statusCode ?? -1) as number, code: e.code as string | undefined }; }
}

async function programme(t: string, school: string, names: string[]) {
  const inst = await inT(t, () => reg.saveInstitution(null, { name: school, type: 'SCHOOL' }));
  const p = await inT(t, () => reg.createProgramme(inst.id, { name: 'Term 1', startDate: MON, slots: [{ name: 'Lunch', priceCents: 2500 }] }));
  await inT(t, () => reg.commitImport(p.id, { rows: names.map((name, i) => ({ row: i + 2, name, group: 'Class 4', guardianPhone: `024100000${i}` })) }, ACTOR));
  const live = await inT(t, () => reg.activate(p.id, ACTOR));
  const list = (await inT(t, () => reg.listMembers(p.id))).items;
  return { p: live, lunch: live.slots[0].id, id: (n: string) => list.find((m) => m.name === n)!.id };
}

async function run() {
  const db = appDb();
  const files = new Map<string, Buffer>();
  setInboxStorageForTests({ save: async (path, data) => void files.set(path, data), read: async (path) => files.get(path)! });
  await db.collection('platform_features').doc(FEATURE_ID).set({
    key: 'meal_programmes', name: 'Meal programmes', description: 'test', group: 'OPERATIONS', isDefault: false, sortOrder: 77,
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).set({ tenantId: ON, platformFeatureId: FEATURE_ID, enabled: true, enabledBy: 'TEST', updatedAt: FieldValue.serverTimestamp() });

  console.log('\nReading a code');
  check('spaces, dashes and case do not matter', codeKey(' ab-12 34\n') === 'AB1234');
  check('a QR that carries a link gives its last part', codeKey('https://example.com/c/FBMXYZ9') === 'FBMXYZ9');
  check('a minted code reads back as itself', (() => { const c = mintCheckInCode(new Uint8Array([1, 2, 3, 4, 5, 6])); return codeKey(c) === c && c.startsWith('FBM'); })());
  check('a code is found on a list, or nobody is', findByCode([{ memberId: 'a', codes: ['AB1234'] }], 'ab 1234')?.memberId === 'a' && findByCode([{ memberId: 'a', codes: ['AB1234'] }], 'zz') === null);
  check('an unknown method reads as the name list', resolveMethod('SMOKE_SIGNAL') === 'LIST' && resolveMethod(undefined) === 'LIST');

  const a = await programme(ON, 'Bright Future School', ['Ama Owusu', 'Kojo Owusu', 'Efua Mensah']);
  const b = await programme(ON, 'Hilltop Academy', ['Yaw Boateng']);

  console.log("\nThe store's choice");
  check('starts as the name list', (await inT(ON, () => ci.getSettings())).method === 'LIST');
  check('can be changed', (await inT(ON, () => ci.setSettings({ method: 'QR' }, ACTOR))).method === 'QR' && (await inT(ON, () => ci.getSettings())).method === 'QR');
  check('only to a real method', (await refused(() => inT(ON, () => ci.setSettings({ method: 'TELEPATHY' }, ACTOR)))).status === 400);

  console.log('\nQR codes');
  const codes = await inT(ON, () => ci.qrCodes(a.p.id));
  const qr = (n: string) => codes.find((c) => c.name === n)!.code;
  check('one each, all different', codes.length === 3 && new Set(codes.map((c) => c.code)).size === 3);
  check('the same codes on a second ask', (await inT(ON, () => ci.qrCodes(a.p.id))).every((c, i) => c.code === codes[i].code));
  check('a code says nothing about the person', !/AMA|OWUSU/i.test(qr('Ama Owusu')));
  const scan = (code: string, programmeId = a.p.id, slotId = a.lunch, date = MON) =>
    inT(ON, () => ci.checkInByCode(programmeId, { code, date, slotId }, ACTOR, { today: TUE }));
  const first = await scan(qr('Ama Owusu'));
  check('a scan records the meal and says who', first.memberName === 'Ama Owusu' && first.duplicate === false && first.serving.status === 'ACTIVE');
  check('a second scan is the same meal, not another', (await scan(qr('Ama Owusu').toLowerCase())).duplicate === true);
  check('and the child is charged once', (await inT(ON, () => svc.statement(a.id('Ama Owusu')))).balance.arrearsCents === 2500);
  check('a code nobody holds is refused', (await refused(() => scan('FBMNOPE12345'))).code === 'UNKNOWN_CODE');
  check('a code from another programme is refused here', (await refused(async () => scan((await inT(ON, () => ci.qrCodes(b.p.id)))[0].code))).code === 'UNKNOWN_CODE');
  const replaced = await inT(ON, () => ci.replaceQrCode(a.id('Kojo Owusu')));
  check('a replaced code is dead', (await refused(() => scan(qr('Kojo Owusu')))).code === 'UNKNOWN_CODE');
  check('the new one works', (await scan(replaced.code)).memberName === 'Kojo Owusu');

  console.log('\nCards');
  await inT(ON, () => ci.setIdentity(a.id('Efua Mensah'), { cardNumber: '0049-2231' }));
  check('a card is kept as typed, matched however it is read', (await inT(ON, () => ci.identity(a.id('Efua Mensah')))).cardNumber === '0049-2231' && (await scan('00492231')).memberName === 'Efua Mensah');
  check('one card, one person, across the store', (await refused(() => inT(ON, () => ci.setIdentity(b.id('Yaw Boateng'), { cardNumber: '0049 2231' })))).code === 'CODE_IN_USE');
  check('too short to be a card', (await refused(() => inT(ON, () => ci.setIdentity(a.id('Ama Owusu'), { cardNumber: '12' })))).status === 400);
  await inT(ON, () => ci.setIdentity(a.id('Efua Mensah'), { cardNumber: '' }));
  check('a card can be taken off, and then no longer works', (await refused(() => scan('00492231', a.p.id, a.lunch, TUE))).code === 'UNKNOWN_CODE');
  await inT(ON, () => ci.setIdentity(a.id('Efua Mensah'), { cardNumber: '0049-2231' }));

  console.log('\nThe serving list');
  const register = await inT(ON, () => svc.register(a.p.id, MON, a.lunch));
  const row = (n: string) => register.rows.find((r: any) => r.name === n) as any;
  check("carries each person's codes", row('Efua Mensah').codes.includes('00492231') && row('Ama Owusu').codes.includes(qr('Ama Owusu')));
  check('so a device can match a scan with no connection', findByCode(register.rows as any, '0049-2231')?.memberId === a.id('Efua Mensah'));

  console.log('\nPhotos');
  const jpg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
  check('starts with none', row('Ama Owusu').hasPhoto === false);
  await inT(ON, () => ci.setPhoto(a.id('Ama Owusu'), { buffer: jpg, mimetype: 'image/jpeg' }));
  const stored = [...files.keys()][0];
  check('kept under an unguessable private path', /^mp-photos\/.+\/.+-[0-9a-f]{32}\.jpg$/.test(stored), stored);
  check('read back through the app', (await inT(ON, () => ci.readPhoto(a.id('Ama Owusu')))).buffer.equals(jpg));
  check('shown on the serving list', ((await inT(ON, () => svc.register(a.p.id, MON, a.lunch))).rows.find((r: any) => r.name === 'Ama Owusu') as any).hasPhoto === true);
  check('only a picture is taken', (await refused(() => inT(ON, () => ci.setPhoto(a.id('Ama Owusu'), { buffer: jpg, mimetype: 'application/pdf' })))).status === 400);
  await inT(ON, () => ci.removePhoto(a.id('Ama Owusu')));
  check('and it can be removed', (await refused(() => inT(ON, () => ci.readPhoto(a.id('Ama Owusu'))))).status === 404);

  console.log('\nFingerprint and face terminals');
  const dev = await inT(ON, () => ci.addDevice({ name: 'Canteen door', programmeId: a.p.id }, ACTOR));
  check('the key is given once', dev.key.startsWith('fbt_') && !(await inT(ON, () => ci.listDevices())).some((d: any) => 'key' in d));
  check('only its hash is kept', !JSON.stringify((await db.collection('tenants').doc(ON).collection('mp_devices').doc(dev.id).get()).data()).includes(dev.key));
  await inT(ON, () => ci.setIdentity(a.id('Ama Owusu'), { terminalUserId: '42' }));
  await inT(ON, () => ci.setIdentity(a.id('Efua Mensah'), { terminalUserId: '43' }));
  check('one terminal number, one person on a programme', (await refused(() => inT(ON, () => ci.setIdentity(a.id('Kojo Owusu'), { terminalUserId: '42' })))).code === 'CODE_IN_USE');
  const t1 = await ci.terminalCheckIn(dev.key, { userId: '43', eventId: 'e1' }, { today: TUE });
  check('a recognised person is served and named', t1.result === 'SERVED' && t1.name === 'Efua Mensah');
  check('the same person again is not a second meal', (await ci.terminalCheckIn(dev.key, { userId: '43', eventId: 'e2' }, { today: TUE })).result === 'ALREADY_SERVED');
  const served = (await db.collection('tenants').doc(ON).collection('mp_servings').where('memberId', '==', a.id('Efua Mensah')).get()).docs.map((d) => d.data() as any).find((s) => s.date === TUE)!;
  check('the meal is recorded against the terminal', served.servedBy.name === 'Canteen door' && served.servedBy.id === `terminal:${dev.id}`);
  check('someone the terminal knows but we do not is refused', (await refused(() => ci.terminalCheckIn(dev.key, { userId: '999' }, { today: TUE }))).code === 'UNKNOWN_USER');
  check('a wrong key is refused', (await refused(() => ci.terminalCheckIn('fbt_not-a-real-key-at-all-000000', { userId: '42' }))).status === 401);
  check('the terminal shows when it was last heard from', (await inT(ON, () => ci.listDevices()))[0].lastResult === 'UNKNOWN_USER');
  const memberDoc = JSON.stringify((await db.collection('tenants').doc(ON).collection('mp_members').doc(a.id('Ama Owusu')).get()).data());
  check('no fingerprint or face data is on the record', !/template|fingerprint|biometric|faceprint/i.test(memberDoc));
  await inT(ON, () => ci.removeDevice(dev.id));
  check('a terminal switched off is refused at once', (await refused(() => ci.terminalCheckIn(dev.key, { userId: '42' }, { today: TUE }))).status === 401);

  const off = await programme(OFF, 'Other School', ['Kwame Osei']);
  const offDev = await inT(OFF, () => ci.addDevice({ name: 'Gate', programmeId: off.p.id }, ACTOR));
  await inT(OFF, () => ci.setIdentity(off.id('Kwame Osei'), { terminalUserId: '1' }));
  check('a store with the module off takes no terminal check-in', (await refused(() => ci.terminalCheckIn(offDev.key, { userId: '1' }, { today: TUE }))).status === 401);

  console.log('\nFaces from the scanner app');
  const tpl = (seed: number) => Array.from({ length: 192 }, (_, i) => Math.sin(seed + i) / 14);
  check('the store can choose the scanner app', (await inT(ON, () => ci.setSettings({ method: 'BIO_SCANNER' }, ACTOR))).method === 'BIO_SCANNER');
  check('a template of the wrong length is not one', cleanFaceTemplates([[0.1, 0.2]]) === null);
  check('four captures are too many', cleanFaceTemplates([tpl(1), tpl(2), tpl(3), tpl(4)]) === null);
  check('text is not a template', cleanFaceTemplates([tpl(1).map(String)]) === null);
  check('a bad capture is refused', (await refused(() => inT(ON, () => ci.setFace(a.id('Ama Owusu'), { templates: [[1, 2, 3]] }, ACTOR)))).status === 400);
  const filesBefore = files.size;
  const enrolled = await inT(ON, () => ci.setFace(a.id('Ama Owusu'), { templates: [tpl(1), tpl(2), tpl(3)], consentAt: '2027-01-11T08:00:00.000Z' }, ACTOR));
  check('three captures are kept', enrolled.hasFace && enrolled.count === 3);
  check('no picture is stored unless one is sent', files.size === filesBefore);
  check('the person shows as enrolled', (await inT(ON, () => ci.identity(a.id('Ama Owusu')))).hasFace === true);
  check('someone not enrolled shows as not', (await inT(ON, () => ci.identity(a.id('Kojo Owusu')))).hasFace === false);
  const reg1 = await inT(ON, () => ci.faceRegister(a.p.id));
  const amaFace = reg1.find((r) => r.memberId === a.id('Ama Owusu'))!;
  check('the scanner list carries the templates', amaFace.templates.length === 3 && amaFace.templates[0].length === 192 && Math.abs(amaFace.templates[0][5] - tpl(1)[5]) < 1e-5);
  check('and everyone else with none', reg1.length === 3 && reg1.filter((r) => r.templates.length === 0).length === 2);
  const faceMember = JSON.stringify((await db.collection('tenants').doc(ON).collection('mp_members').doc(a.id('Ama Owusu')).get()).data());
  check('templates are not on the member record', !/templates/i.test(faceMember));
  await inT(ON, () => ci.setFace(a.id('Ama Owusu'), { templates: [tpl(9)] }, ACTOR));
  const faceDoc = (await db.collection('tenants').doc(ON).collection('mp_faces').doc(a.id('Ama Owusu')).get()).data() as any;
  check('a re-capture replaces the old one and keeps the consent', faceDoc.count === 1 && faceDoc.consentAt?.toDate().toISOString() === '2027-01-11T08:00:00.000Z');
  await inT(ON, () => ci.setFace(a.id('Ama Owusu'), { templates: [tpl(1)], photo: { buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]), mimetype: 'image/jpeg' } }, ACTOR));
  check('a picture sent with it goes to the private photo store', (await inT(ON, () => ci.identity(a.id('Ama Owusu')))).hasPhoto === true);
  await db.collection('tenants').doc(ON).collection('mp_members').doc(a.id('Kojo Owusu')).set({ personId: a.id('Ama Owusu') }, { merge: true });
  check("a copied record finds its owner's face", (await inT(ON, () => ci.identity(a.id('Kojo Owusu')))).hasFace === true);
  await db.collection('tenants').doc(ON).collection('mp_members').doc(a.id('Kojo Owusu')).set({ personId: FieldValue.delete() }, { merge: true });
  check('removing it leaves nothing', (await inT(ON, () => ci.removeFace(a.id('Ama Owusu')))).hasFace === false && !(await db.collection('tenants').doc(ON).collection('mp_faces').doc(a.id('Ama Owusu')).get()).exists);
  check('and the photo stays', (await inT(ON, () => ci.identity(a.id('Ama Owusu')))).hasPhoto === true);
  check('another store reads none of it', (await inT(OFF, () => ci.faceRegister(a.p.id))).length === 0);

  setInboxStorageForTests(null);
  for (const t of [ON, OFF]) await db.recursiveDelete(db.collection('tenants').doc(t));
  const keys = await db.collection('mp_device_keys').where('tenantId', 'in', [ON, OFF]).get();
  await Promise.all(keys.docs.map((d) => d.ref.delete()));
  await db.collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).delete().catch(() => {});
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

run().catch((e) => { console.error(e); process.exit(1); });
