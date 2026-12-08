#!/usr/bin/env tsx
/**
 * PURE test for the Parents page (lib/meal-parents.ts): every parent, one per
 * phone number, with the children linked to it. No emulator.
 *
 * Pins:
 *   - siblings share one parent (one number = one parent), across programmes
 *   - a child with two parents appears under both, main and second marked
 *   - the name shown is the one most records use; the others are reported
 *   - capitals and spacing are not a different name
 *   - a parent whose children have all left is flagged, not dropped
 *   - a child on a parent-paid programme with no number is listed as a gap;
 *     a company's staff (the company pays) and a leaver are not
 *   - each child carries its own balance; nothing is netted or summed here
 *   - the same number twice on one child is still one row
 *   - every child is listed once in the Children view, whoever pays, with
 *     whether their face is enrolled and the day of their last meal
 *
 *   cd server && npx tsx scripts/test-meal-parents.ts
 */
import { buildParents, pickName, type ParentsMemberIn } from '../src/lib/meal-parents.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}

const MUM = '+233241112222';
const DAD = '+233205556666';
const AUNTIE = '+233279990000';

const m = (id: string, programmeId: string, name: string, group: string, guardians: ParentsMemberIn['guardians'], status = 'ACTIVE'): ParentsMemberIn => ({
  id, programmeId, name, group, externalId: null, status, notes: '', guardians,
});

const view = buildParents({
  programmes: [
    { id: 'sun', name: 'Lunch 2026/27', institutionName: 'Sunrise Montessori', status: 'ACTIVE', guardianPays: true },
    { id: 'old', name: 'Lunch 2025/26', institutionName: 'Sunrise Montessori', status: 'ENDED', guardianPays: true },
    { id: 'co', name: 'Staff lunch', institutionName: 'Adansi Travels', status: 'ACTIVE', guardianPays: false },
  ],
  members: [
    {
      ...m('kofi', 'sun', 'Kofi Mensah', 'Basic 4', [
        { name: 'Ama Mensah', phone: MUM, primary: true },
        { name: 'Yaw Mensah', phone: DAD, primary: false },
      ]),
      face: { enrolledAt: '2026-11-16T09:00:00.000Z', captures: 3 },
    },
    m('esi', 'sun', 'Esi Mensah', 'Basic 1', [{ name: 'AMA  MENSAH', phone: MUM, primary: true }]),
    m('kofi-old', 'old', 'Kofi Mensah', 'Basic 3', [{ name: 'Mrs Mensah', phone: MUM, primary: true }], 'INACTIVE'),
    m('abena', 'sun', 'Abena Owusu', 'Basic 2', [
      { name: 'Auntie Akos', phone: AUNTIE, primary: true },
      { name: 'Auntie Akos', phone: AUNTIE, primary: false },
    ]),
    m('yaa', 'old', 'Yaa Boateng', 'Basic 6', [{ name: '', phone: '+233501234567', primary: true }], 'INACTIVE'),
    m('kwame', 'sun', 'Kwame Asante', 'Basic 4', []),
    m('gone', 'sun', 'Akua Left', 'Basic 4', [], 'INACTIVE'),
    m('staff', 'co', 'Efua Staff', 'Sales', []),
  ],
  balances: new Map([
    ['kofi', { advanceCents: 4000, arrearsCents: 0, refundHeldCents: 0, lastServedDate: '2026-11-13' }],
    ['esi', { advanceCents: 0, arrearsCents: 1500, refundHeldCents: 0 }],
    ['abena', { advanceCents: 0, arrearsCents: 0, refundHeldCents: 500 }],
  ]),
});

const byPhone = (p: string) => view.parents.find((x) => x.phone === p)!;

console.log('\nOne number, one parent');
const mum = byPhone(MUM);
check('four parents in all', view.parents.length === 4, String(view.parents.length));
check('Mum has three children (two now, one from last year)', mum.children.length === 3);
check('her id is the digits of the number', mum.guardianId === '233241112222');
check('current children first, then by name', mum.children.map((c) => c.id).join() === 'esi,kofi,kofi-old', mum.children.map((c) => c.id).join());
check('two active children', mum.activeChildren === 2 && !mum.allLeft);
check('programme names travel with each child', mum.children[2].programmeName === 'Lunch 2025/26' && mum.children[2].institutionName === 'Sunrise Montessori');

console.log('\nMain and second parent');
const dad = byPhone(DAD);
check('Dad has Kofi only', dad.children.length === 1 && dad.children[0].id === 'kofi');
check('Kofi under Mum is "main"', mum.children.find((c) => c.id === 'kofi')!.isMain === true);
check('Kofi under Dad is "second"', dad.children[0].isMain === false);
check('the child lists both parents, main first', dad.children[0].guardians.map((g) => g.phone).join() === `${MUM},${DAD}`);

console.log('\nNames');
check('the name most records use wins', mum.name === 'Ama Mensah', mum.name);
check('capitals and spacing are not another name', !mum.otherNames.some((n) => n.toLowerCase().includes('ama')), JSON.stringify(mum.otherNames));
check('"Mrs Mensah" is reported as another name', mum.otherNames.join() === 'Mrs Mensah', JSON.stringify(mum.otherNames));
check('Dad has no other name', dad.otherNames.length === 0);
check('on a tie, the main parent\'s name', pickName([{ name: 'Dad', primary: false }, { name: 'Yaw', primary: true }]) === 'Yaw');
check('an empty name is never chosen', pickName([{ name: '', primary: true }, { name: 'Kojo', primary: false }]) === 'Kojo');

console.log('\nLeavers and gaps');
const yaa = byPhone('+233501234567');
check('a parent whose children have all left is kept and flagged', yaa.allLeft === true && yaa.activeChildren === 0);
check('a parent with no name sorts last', view.parents.at(-1)!.phone === '+233501234567');
check('Kwame (no number, still here) is a gap', view.noParent.map((c) => c.id).join() === 'kwame', view.noParent.map((c) => c.id).join());
check('a leaver with no number is not a gap', !view.noParent.some((c) => c.id === 'gone'));
check('company staff are not a gap: the company pays', !view.noParent.some((c) => c.id === 'staff'));

console.log('\nMoney');
check('each child carries its own balance', mum.children.find((c) => c.id === 'kofi')!.advanceCents === 4000 && mum.children.find((c) => c.id === 'esi')!.arrearsCents === 1500);
check('Kofi\'s balance is the same under Dad', dad.children[0].advanceCents === 4000);
check('a refund waiting is carried', byPhone(AUNTIE).children[0].refundHeldCents === 500);
check('no balance doc reads as zero', mum.children.find((c) => c.id === 'kofi-old')!.advanceCents === 0);

console.log('\nOddities');
check('the same number twice on one child is one row', byPhone(AUNTIE).children.length === 1);
check('programmes are listed for the filter', view.programmes.length === 3 && view.programmes.find((p) => p.id === 'co')!.guardianPays === false);

console.log('\nThe Children view');
const kid = (id: string) => view.children.find((c) => c.id === id)!;
check('every child is listed once, whoever pays', view.children.length === 8 && new Set(view.children.map((c) => c.id)).size === 8, String(view.children.length));
check('a child with two parents is still one row', view.children.filter((c) => c.id === 'kofi').length === 1);
check('company staff and a child with no number are there too', !!kid('staff') && !!kid('kwame'));
check('current children come before leavers', view.children.findIndex((c) => c.status !== 'ACTIVE') === 5, String(view.children.findIndex((c) => c.status !== 'ACTIVE')));
check('by class, then name', view.children.slice(0, 5).map((c) => c.id).join() === 'esi,abena,kofi,kwame,staff', view.children.slice(0, 5).map((c) => c.id).join());
check('an enrolled face is reported with its date and captures', kid('kofi').faceEnrolled && kid('kofi').faceCaptures === 3 && kid('kofi').faceEnrolledAt === '2026-11-16T09:00:00.000Z');
check('a child with no face is not enrolled', kid('esi').faceEnrolled === false && kid('esi').faceCaptures === 0 && kid('esi').faceEnrolledAt === null);
check('the last meal is the day on their balance', kid('kofi').lastServedDate === '2026-11-13' && kid('esi').lastServedDate === null);
check('the same is on the child under each parent', mum.children.find((c) => c.id === 'kofi')!.faceEnrolled && dad.children[0].lastServedDate === '2026-11-13');
check('and on a child with no parent', view.noParent[0].faceEnrolled === false && view.noParent[0].lastServedDate === null);
check('the main parent is first on the child', kid('kofi').guardians[0].phone === MUM && kid('kofi').advanceCents === 4000);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
