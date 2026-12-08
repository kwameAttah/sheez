#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL PROGRAMMES, step 2 (the register).
 *
 * Pins:
 *   - a school and a company start from different rules, each changeable alone
 *   - a price change is added to the history, never written over it
 *   - a programme cannot go live until its checklist is complete, and going
 *     live records who signed it off
 *   - an upload is previewed without saving, and the same file twice adds
 *     nobody (UAT-01)
 *   - siblings share one guardian; a guardian is found by phone with their wards
 *   - a possible duplicate is never merged without a decision (UAT-02)
 *   - a child missing from a new list is only inactivated when staff say so,
 *     and only if the server also finds them missing
 *   - a typed-in member goes through the same duplicate check
 *   - leaving is a status with a reason; nothing is deleted
 *   - one store cannot read another's members
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-programmes.ts'
 */
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { mealProgrammeService as svc } from '../src/services/meal-programme.service.js';

const T = 'test-meal-programmes';
const OTHER = 'test-meal-programmes-other';
const ACTOR = { id: 'u1', name: 'Akosua' };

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
const inT = <X>(fn: () => Promise<X>, tenantId = T) => tenantStorage.run({ tenantId, tenantSlug: '' }, fn);
async function refused(fn: () => Promise<unknown>): Promise<{ status: number; code?: string; message: string }> {
  try {
    await fn();
    return { status: 0, message: '' };
  } catch (e: any) {
    return { status: e.statusCode ?? -1, code: e.code, message: e.message };
  }
}

const LIST = [
  { row: 2, name: 'Ama Owusu', group: 'Class 4', externalId: 'S-101', guardianName: 'Abena Owusu', guardianPhone: '0241234567' },
  { row: 3, name: 'Kojo Owusu', group: 'Class 2', externalId: 'S-102', guardianName: 'Abena Owusu', guardianPhone: '0241234567' },
  { row: 4, name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' },
  { row: 5, name: '', group: 'Class 1', guardianPhone: '0241111111' },
];

async function run() {
  console.log('\nSchools, companies and their rules');
  const school = await inT(() => svc.saveInstitution(null, { name: 'Bright Future School', type: 'SCHOOL', contactName: 'Mr Asante' }));
  const company = await inT(() => svc.saveInstitution(null, { name: 'Volta Logistics', type: 'COMPANY' }));
  check('a school and a company are created', school.type === 'SCHOOL' && company.type === 'COMPANY');
  check('the same name twice is refused', (await refused(() => inT(() => svc.saveInstitution(null, { name: 'bright future school', type: 'SCHOOL' })))).status === 409);

  let lunch = await inT(() => svc.createProgramme(school.id, { name: 'Term 1 lunch', startDate: '2027-01-11' }));
  const staff = await inT(() => svc.createProgramme(company.id, { name: 'Staff lunch', startDate: '2027-01-11' }));
  check('a school starts: check-in, guardian pays, prepaid allowed', lunch.countBasis === 'CHECK_IN' && lunch.payer === 'GUARDIAN' && lunch.allowAdvance === true);
  check('a company starts: by order, the company pays', staff.countBasis === 'ORDER' && staff.payer === 'INSTITUTION');
  check('both start as drafts', lunch.status === 'DRAFT' && staff.status === 'DRAFT');
  lunch = await inT(() => svc.updateProgramme(lunch.id, { chargeTrigger: 'COLLECTED', billingInterval: 'WEEK' }));
  check('one rule changes without touching the others', lunch.billingInterval === 'WEEK' && lunch.payer === 'GUARDIAN' && lunch.countBasis === 'CHECK_IN');
  check('an end date before the start is refused', (await refused(() => inT(() => svc.updateProgramme(lunch.id, { endDate: '2026-12-01' })))).status === 400);

  console.log('\nSlots and prices');
  lunch = await inT(() => svc.updateProgramme(lunch.id, { slots: [{ name: 'Lunch', priceCents: 2500 }, { name: 'Snack', priceCents: 800 }] }));
  check('two slots, each with its own price', lunch.slots.length === 2 && lunch.slots[0].prices[0].priceCents === 2500);
  const lunchSlot = lunch.slots[0];
  lunch = await inT(() => svc.updateProgramme(lunch.id, {
    slots: [{ id: lunchSlot.id, name: 'Lunch', priceCents: 3000, effectiveFrom: '2027-03-01' }, { id: lunch.slots[1].id, name: 'Snack' }],
  }));
  const hist = lunch.slots[0].prices;
  check('a new price is ADDED with its date; the old one stays', hist.length === 2 && hist[0].priceCents === 2500 && hist[1].effectiveFrom === '2027-03-01');
  check('a slot sent without a price keeps its price', lunch.slots[1].prices.length === 1 && lunch.slots[1].prices[0].priceCents === 800);
  check('the same slot name twice is refused', (await refused(() => inT(() => svc.updateProgramme(lunch.id, { slots: [{ name: 'Lunch' }, { name: 'lunch' }] })))).status === 400);

  console.log('\nGo-live checklist');
  check('with no members it is not ready', lunch.checklist.ready === false && lunch.checklist.items.find((i) => i.key === 'members')?.done === false);
  const early = await refused(() => inT(() => svc.activate(lunch.id, ACTOR)));
  check('going live is refused, naming what is missing', early.status === 409 && early.message.includes('Members added'));

  console.log('\nFirst upload');
  const preview = await inT(() => svc.previewImport(lunch.id, LIST));
  check('the preview sorts the rows', preview.counts.NEW === 3 && preview.counts.PROBLEM === 1);
  check('…and saves nothing', (await inT(() => svc.listMembers(lunch.id))).items.length === 0);
  const first = await inT(() => svc.commitImport(lunch.id, { rows: LIST, filename: 'term1.xlsx' }, ACTOR));
  check('three added, the unreadable row skipped', first.created === 3 && first.skipped === 1 && first.updated === 0);
  let list = await inT(() => svc.listMembers(lunch.id));
  check('listed by class, then name', list.items.map((m) => m.name).join(',') === 'Kojo Owusu,Ama Owusu,Efua Mensah' && list.groups.join(',') === 'Class 2,Class 4');
  const ama = list.items.find((m) => m.name === 'Ama Owusu')!;
  check('the guardian is saved in one phone format, as primary', ama.guardians[0].phone === '+233241234567' && ama.guardians[0].primary);

  const g = await inT(() => svc.guardianByPhone('024 123 4567'));
  check('one guardian, two wards, found by a locally typed number', g?.wards.length === 2 && g.name === 'Abena Owusu');
  check('…each with its class and programme', g?.wards[0].group === 'Class 4' && g.wards[0].programmeName === 'Term 1 lunch');
  check('an unknown number is nobody', (await inT(() => svc.guardianByPhone('0200000000'))) === null);

  console.log('\nThe same file again (UAT-01)');
  const again = await inT(() => svc.commitImport(lunch.id, { rows: LIST, filename: 'term1.xlsx' }, ACTOR));
  check('nobody added, nobody changed', again.created === 0 && again.updated === 0 && again.unchanged === 3);
  check('still three members', (await inT(() => svc.listMembers(lunch.id))).items.length === 3);
  check('the guardian still has exactly two wards', (await inT(() => svc.guardianByPhone('0241234567')))?.wards.length === 2);

  console.log('\nGoing live');
  lunch = await inT(() => svc.getProgramme(lunch.id));
  check('the checklist is now complete', lunch.checklist.ready === true && lunch.checklist.activeMembers === 3);
  lunch = await inT(() => svc.activate(lunch.id, ACTOR));
  check('live, and signed off by name', lunch.status === 'ACTIVE' && lunch.signedOffBy === 'Akosua' && !!lunch.signedOffAt);

  console.log('\nA new term');
  const TERM2 = [
    { row: 2, name: 'Ama Owusu', group: 'Class 5', externalId: 'S-101', guardianPhone: '0241234567' },
    { row: 3, name: 'Efua Mensa', group: 'Class 5', guardianPhone: '0209998877' }, // misspelt
    { row: 4, name: 'Yaw Boateng', group: 'Class 1', guardianPhone: '0277000111', secondPhone: '0277000222' },
  ];
  const p2 = await inT(() => svc.previewImport(lunch.id, TERM2));
  check('moved up = changed; misspelt = a question; one new; one missing', p2.counts.CHANGED === 1 && p2.counts.POSSIBLE_DUPLICATE === 1 && p2.counts.NEW === 1 && p2.counts.MISSING === 1);
  const dupRow = p2.rows.find((r) => r.kind === 'POSSIBLE_DUPLICATE')!;
  check('the question shows who it may be', dupRow.member?.name === 'Efua Mensah');
  check('the missing child is Kojo', p2.missing[0].name === 'Kojo Owusu');

  const undecided = await inT(() => svc.commitImport(lunch.id, { rows: TERM2 }, ACTOR));
  check('with no decisions: the change and the new one apply, the question waits', undecided.created === 1 && undecided.updated === 1 && undecided.skipped === 1 && undecided.inactivated === 0);
  list = await inT(() => svc.listMembers(lunch.id));
  check('Ama moved to Class 5', list.items.find((m) => m.name === 'Ama Owusu')?.group === 'Class 5');
  check('Kojo is still active: an upload alone removes no one', list.items.find((m) => m.name === 'Kojo Owusu')?.status === 'ACTIVE');
  const yaw = list.items.find((m) => m.name === 'Yaw Boateng')!;
  check('a second phone is a second payer, not the primary', yaw.guardians.length === 2 && yaw.guardians.filter((x) => x.primary).length === 1);

  const efua = list.items.find((m) => m.name === 'Efua Mensah')!;
  const kojo = list.items.find((m) => m.name === 'Kojo Owusu')!;
  const decided = await inT(() => svc.commitImport(lunch.id, {
    rows: TERM2,
    decisions: { '3': { action: 'UPDATE', memberId: efua.id } },
    missing: { [kojo.id]: 'INACTIVATE', [ama.id]: 'INACTIVATE' },
  }, ACTOR));
  check('decided "same person": updated, not duplicated', decided.updated === 1 && decided.created === 0);
  check('only the child the server ALSO found missing is inactivated', decided.inactivated === 1);
  list = await inT(() => svc.listMembers(lunch.id));
  check('Efua is one record, renamed and in Class 5', list.items.filter((m) => m.name.startsWith('Efua')).length === 1 && list.items.find((m) => m.id === efua.id)?.group === 'Class 5');
  check('Ama, who IS on the list, was not inactivated', list.items.find((m) => m.id === ama.id)?.status === 'ACTIVE');
  const kojoNow = list.items.find((m) => m.id === kojo.id)!;
  check('Kojo is inactive, with the reason on record', kojoNow.status === 'INACTIVE' && kojoNow.statusHistory.some((h) => h.reason === 'Not on the uploaded list'));
  check('counts follow', list.counts.active === 3 && list.counts.inactive === 1);

  const foreign = await inT(() => svc.commitImport(lunch.id, { rows: [{ row: 2, name: 'Efua Mensaa', group: 'Class 5', guardianPhone: '0209998877' }], decisions: { '2': { action: 'UPDATE', memberId: 'not-a-member' } } }, ACTOR));
  check('a decision pointing outside the programme is ignored', foreign.updated === 0 && foreign.created === 0);

  const back = await inT(() => svc.commitImport(lunch.id, { rows: [{ row: 2, name: 'Kojo Owusu', group: 'Class 3', externalId: 'S-102', guardianPhone: '0241234567' }] }, ACTOR));
  list = await inT(() => svc.listMembers(lunch.id));
  check('a leaver back on a list returns as the SAME record', back.updated === 1 && list.items.find((m) => m.id === kojo.id)?.status === 'ACTIVE' && list.items.length === 4);

  console.log('\nTyped in by hand');
  const typed = await inT(() => svc.addMember(lunch.id, { name: 'Adwoa Sarpong', group: 'Class 1', guardianPhone: '0245556667' }, ACTOR));
  check('a new member can be typed in', typed.status === 'ACTIVE' && typed.guardians.length === 1);
  const dup = await refused(() => inT(() => svc.addMember(lunch.id, { name: 'adwoa sarpong', group: 'Class 1', guardianPhone: '0245556667' }, ACTOR)));
  check('the same child typed again is refused', dup.status === 409 && dup.code === 'MEMBER_EXISTS');
  const near = await refused(() => inT(() => svc.addMember(lunch.id, { name: 'Adwoa Sarpon', group: 'Class 1', guardianPhone: '0245556667' }, ACTOR)));
  check('a near match asks first', near.status === 409 && near.code === 'MEMBER_POSSIBLE_DUPLICATE');
  const sure = await inT(() => svc.addMember(lunch.id, { name: 'Adwoa Sarpon', group: 'Class 1', guardianPhone: '0245556667', confirmNotDuplicate: true }, ACTOR));
  check('…and adds once staff confirm it is someone else', sure.name === 'Adwoa Sarpon');
  check('a school member with no guardian phone is refused', (await refused(() => inT(() => svc.addMember(lunch.id, { name: 'No Phone', group: 'Class 1' }, ACTOR)))).status === 400);
  const emp = await inT(() => svc.addMember(staff.id, { name: 'Kofi Mensah', group: 'Finance', externalId: 'E-014' }, ACTOR));
  check('a company member needs none', emp.guardians.length === 0);

  console.log('\nEditing a member');
  const edited = await inT(() => svc.updateMember(typed.id, { group: 'Class 2', guardians: [{ name: 'Mr Sarpong', phone: '0245550000', primary: true }] }));
  check('class and guardian can be changed', edited.group === 'Class 2' && edited.guardians[0].phone === '+233245550000');
  check('the old number no longer finds the child', !(await inT(() => svc.guardianByPhone('0245556667')))?.wards.some((w) => w.memberId === typed.id));
  check('the new number does', (await inT(() => svc.guardianByPhone('0245550000')))?.wards[0].memberId === typed.id);
  check('a school number already in use is refused', (await refused(() => inT(() => svc.updateMember(typed.id, { externalId: 's-101' })))).status === 409);
  const left = await inT(() => svc.setMemberStatus(typed.id, 'INACTIVE', 'Moved abroad', ACTOR));
  check('leaving is a status with a reason, by a named person', left.status === 'INACTIVE' && left.statusHistory.at(-1)?.reason === 'Moved abroad' && left.statusHistory.at(-1)?.by === 'Akosua');
  check('the record is still there', (await inT(() => svc.listMembers(lunch.id, { status: 'INACTIVE' }))).items.some((m) => m.id === typed.id));

  console.log('\nSearch, history, isolation');
  check('search by name', (await inT(() => svc.listMembers(lunch.id, { q: 'owusu' }))).items.length === 2);
  check('search by guardian number', (await inT(() => svc.listMembers(lunch.id, { q: '0277000111' }))).items[0]?.name === 'Yaw Boateng');
  check('filter by class', (await inT(() => svc.listMembers(lunch.id, { group: 'class 5' }))).items.length === 2);
  const history = await inT(() => svc.listImports(lunch.id));
  check('every upload is on record, newest first, with who did it', history.length === 6 && history[0].by === 'Akosua' && history.at(-1)?.filename === 'term1.xlsx');
  const all = await inT(() => svc.listInstitutions());
  check('the list shows each school with its programmes', all.find((i) => i.id === school.id)?.programmes[0].name === 'Term 1 lunch');
  check('another store sees no schools', (await inT(() => svc.listInstitutions(), OTHER)).length === 0);
  check('…and cannot open this programme by id', (await refused(() => inT(() => svc.listMembers(lunch.id), OTHER))).status === 404);
  check('…or find this guardian', (await inT(() => svc.guardianByPhone('0241234567'), OTHER)) === null);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  const db = appDb();
  const wipe = async () => {
    for (const t of [T, OTHER]) await db.recursiveDelete(db.collection('tenants').doc(t));
  };
  await wipe();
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
