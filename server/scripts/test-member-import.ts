#!/usr/bin/env tsx
/**
 * Pure test for the member-list import rules (src/lib/member-import.ts).
 * No emulator:
 *
 *   cd server && npx tsx scripts/test-member-import.ts
 */
import {
  mapImportHeaders,
  namesLookAlike,
  planImport,
  resolveImport,
  type ExistingMember,
  type ImportRowInput,
} from '../src/lib/member-import.js';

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

const SCHOOL = { requireGuardianPhone: true };
const COMPANY = { requireGuardianPhone: false };
let n = 1;
const row = (o: Partial<ImportRowInput>): ImportRowInput => ({
  row: ++n,
  name: '',
  group: '',
  ...o,
});
const member = (o: Partial<ExistingMember> & { id: string; name: string }): ExistingMember => ({
  group: 'Class 4',
  externalId: null,
  status: 'ACTIVE',
  guardianPhones: [],
  guardianName: null,
  ...o,
});
const kinds = (p: ReturnType<typeof planImport>) => p.rows.map((r) => r.kind).join(',');

console.log('\nHeadings');
const mapped = mapImportHeaders({
  'Student Name': '  Ama   Owusu ',
  Class: 'Class 4',
  'Admission No.': 'S-101',
  "Parent's Phone": '024 123 4567',
  'Parent Name': 'Mrs Owusu',
});
check('a school\'s own headings are understood', mapped.name === 'Ama Owusu' && mapped.group === 'Class 4' && mapped.externalId === 'S-101');
check('…including the parent phone and name', mapped.guardianPhone === '024 123 4567' && mapped.guardianName === 'Mrs Owusu');
const staff = mapImportHeaders({ Employee: 'Kofi Mensah', Department: 'Finance', 'Staff ID': 'E7' });
check('a company list maps the same way', staff.name === 'Kofi Mensah' && staff.group === 'Finance' && staff.externalId === 'E7');

console.log('\nA first upload');
const first = planImport(
  [
    row({ name: 'Ama Owusu', group: 'Class 4', externalId: 'S-101', guardianPhone: '0241234567', guardianName: 'Mrs Owusu' }),
    row({ name: 'Kojo Owusu', group: 'Class 2', externalId: 'S-102', guardianPhone: '0241234567' }),
    row({ name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' }),
  ],
  [],
  SCHOOL,
);
check('every readable row is NEW', kinds(first) === 'NEW,NEW,NEW');
check('the phone is saved in one format', first.rows[0].values.guardianPhone === '+233241234567');
check('two children may share one parent phone', first.rows[1].kind === 'NEW');

console.log('\nProblems');
const bad = planImport(
  [
    row({ name: '', group: 'Class 1', guardianPhone: '0241234567' }),
    row({ name: 'No Class', group: '', guardianPhone: '0241234567' }),
    row({ name: 'Bad Phone', group: 'Class 1', guardianPhone: '05460448769' }),
    row({ name: 'No Phone', group: 'Class 1' }),
  ],
  [],
  SCHOOL,
);
check('missing name, class, phone and a malformed phone are all PROBLEMs', kinds(bad) === 'PROBLEM,PROBLEM,PROBLEM,PROBLEM');
check('the reason names the bad number', bad.rows[2].reasons[0].includes('05460448769'));
check('a company row needs no phone', planImport([row({ name: 'Kofi Mensah', group: 'Finance' })], [], COMPANY).rows[0].kind === 'NEW');

console.log('\nThe same file again (UAT-01)');
const existing: ExistingMember[] = [
  member({ id: 'm1', name: 'Ama Owusu', group: 'Class 4', externalId: 'S-101', guardianPhones: ['+233241234567'], guardianName: 'Mrs Owusu' }),
  member({ id: 'm2', name: 'Kojo Owusu', group: 'Class 2', externalId: 'S-102', guardianPhones: ['+233241234567'] }),
  member({ id: 'm3', name: 'Efua Mensah', group: 'Class 4', guardianPhones: ['+233209998877'] }),
];
const again = planImport(
  [
    row({ name: 'ama  OWUSU', group: 'Class 4', externalId: 's-101', guardianPhone: '+233 24 123 4567', guardianName: 'Mrs Owusu' }),
    row({ name: 'Kojo Owusu', group: 'Class 2', externalId: 'S-102', guardianPhone: '0241234567' }),
    row({ name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' }),
  ],
  existing,
  SCHOOL,
);
check('matched by number, by name+phone', again.rows[0].matchedBy === 'EXTERNAL_ID' && again.rows[2].matchedBy === 'NAME_AND_PHONE');
check('nobody is NEW and nobody is missing', again.counts.NEW === 0 && again.counts.MISSING === 0);
check('capitals, spacing and phone format are not changes', again.rows[0].kind === 'UNCHANGED');
check('the others are UNCHANGED too', again.rows[1].kind === 'UNCHANGED' && again.rows[2].kind === 'UNCHANGED');
check('writing it updates nobody either', resolveImport(again, {}).every((a) => a.action === 'NONE'));
check('writing it creates nobody', resolveImport(again, {}).filter((a) => a.action === 'CREATE').length === 0);

console.log('\nA new term');
const term = planImport(
  [
    row({ name: 'Ama Owusu', group: 'Class 5', externalId: 'S-101', guardianPhone: '0241234567' }),
    row({ name: 'Efua Mensah', group: 'Class 5', guardianPhone: '0209998877' }),
    row({ name: 'Yaw Boateng', group: 'Class 1', guardianPhone: '0277000111' }),
  ],
  existing,
  SCHOOL,
);
check('a child who moved up is CHANGED, class old → new', term.rows[0].kind === 'CHANGED' && term.rows[0].changes[0].from === 'Class 4' && term.rows[0].changes[0].to === 'Class 5');
check('…found by name and phone when there is no school number', term.rows[1].kind === 'CHANGED' && term.rows[1].matchedBy === 'NAME_AND_PHONE');
check('a new starter is NEW', term.rows[2].kind === 'NEW');
check('the child left off the list is reported, not removed', term.missing.length === 1 && term.missing[0].memberId === 'm2');
const applied = resolveImport(term, {});
check('no action ever targets the missing child', !applied.some((a) => a.memberId === 'm2'));

console.log('\nNever merged on a guess (UAT-02)');
const twins = planImport(
  [row({ name: 'Ama Owusu', group: 'Class 4', guardianPhone: '0241234567' })],
  [
    member({ id: 'a', name: 'Ama Owusu', group: 'Class 4', guardianPhones: ['+233241234567'] }),
    member({ id: 'b', name: 'Ama Owusu', group: 'Class 4', guardianPhones: ['+233241234567'] }),
  ],
  SCHOOL,
);
check('two existing children fit equally: a person decides', twins.rows[0].kind === 'POSSIBLE_DUPLICATE');
const spelt = planImport(
  [row({ name: 'Efua Mensa', group: 'Class 4', guardianPhone: '0209998877' })],
  existing,
  SCHOOL,
);
check('a near-spelling with the same phone is a question, not a new child', spelt.rows[0].kind === 'POSSIBLE_DUPLICATE' && spelt.rows[0].memberId === 'm3');
check('…and the child it may be is not reported missing meanwhile', !spelt.missing.some((m) => m.memberId === 'm3'));
check('undecided, it writes nothing', resolveImport(spelt, {})[0].action === 'NONE');
check('decided "same person", it updates that member', resolveImport(spelt, { [spelt.rows[0].row]: { action: 'UPDATE', memberId: 'm3' } })[0].memberId === 'm3');
check('decided "different", it adds a new one', resolveImport(spelt, { [spelt.rows[0].row]: { action: 'ADD_NEW' } })[0].action === 'CREATE');
const namesake = planImport(
  [row({ name: 'Ama Owusu', group: 'Class 1', guardianPhone: '0500000001' })],
  existing,
  SCHOOL,
);
check('same name, different class AND phone: asked, not assumed', namesake.rows[0].kind === 'POSSIBLE_DUPLICATE');
const reused = planImport(
  [row({ name: 'Somebody Else', group: 'Class 4', externalId: 'S-101', guardianPhone: '0500000002' })],
  existing,
  SCHOOL,
);
check('a school number now on a different name is a question', reused.rows[0].kind === 'POSSIBLE_DUPLICATE' && reused.rows[0].reasons[0].includes('Ama Owusu'));

console.log('\nDuplicates inside the file');
const inFile = planImport(
  [
    row({ name: 'Yaw Boateng', group: 'Class 1', guardianPhone: '0277000111' }),
    row({ name: 'yaw boateng', group: 'Class 1', guardianPhone: '0277000111' }),
  ],
  [],
  SCHOOL,
);
check('the second copy points at the first', inFile.rows[1].kind === 'POSSIBLE_DUPLICATE' && inFile.rows[1].duplicateOfRow === inFile.rows[0].row);
check('only one is created by default', resolveImport(inFile, {}).filter((a) => a.action === 'CREATE').length === 1);

console.log('\nSafety');
const twoOnOne = planImport(
  [
    row({ name: 'Efua Mensa', group: 'Class 4', guardianPhone: '0209998877' }),
    row({ name: 'Efua Mensahh', group: 'Class 4', guardianPhone: '0209998877' }),
  ],
  existing,
  SCHOOL,
);
const both = resolveImport(twoOnOne, {
  [twoOnOne.rows[0].row]: { action: 'UPDATE', memberId: 'm3' },
  [twoOnOne.rows[1].row]: { action: 'UPDATE', memberId: 'm3' },
});
check('two rows can never be written onto one member', both.filter((a) => a.action === 'UPDATE').length === 1);
const forced = resolveImport(bad, { [bad.rows[0].row]: { action: 'ADD_NEW' } });
check('a PROBLEM row is never written, whatever is sent', forced.every((a) => a.action === 'NONE'));
const back = planImport(
  [row({ name: 'Kojo Owusu', group: 'Class 3', externalId: 'S-102', guardianPhone: '0241234567' })],
  [member({ id: 'm2', name: 'Kojo Owusu', group: 'Class 2', externalId: 'S-102', status: 'INACTIVE', guardianPhones: ['+233241234567'] })],
  SCHOOL,
);
check('a leaver back on the list is shown as returning', back.rows[0].changes.some((c) => c.field === 'status' && c.to === 'ACTIVE'));
check('an inactive member is never reported missing', planImport([], [member({ id: 'x', name: 'Gone', status: 'INACTIVE' })], SCHOOL).missing.length === 0);
check('names in another order look alike', namesLookAlike('Owusu Ama', 'Ama Owusu'));
check('different people do not', !namesLookAlike('Ama Owusu', 'Kofi Mensah'));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
