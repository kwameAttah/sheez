#!/usr/bin/env tsx
/**
 * PURE test for the meal attendance report (lib/meal-attendance.ts): who ate
 * and who did not over a stretch of days. No emulator.
 *
 * Pins:
 *   - only days on which meals were served count; a serving day with no meal at
 *     all is "no meals recorded" and nobody is marked absent for it
 *   - today, with nothing served yet, does not count
 *   - someone on the list at go-live is expected from the start date; someone
 *     added later from the day they were added; someone who left, until then
 *   - a meal eaten always counts, even on a day the rules now call off
 *   - two meals a day: eating one is "some", and the rate counts meals
 *   - per class and per person totals add up to the whole
 *   - the register marks are one character per day, and stop past 62 days
 *
 *   cd server && npx tsx scripts/test-meal-attendance.ts
 */
import { buildAttendance, datesBetween, isoWeekday, type AttendanceInput, type AttendanceMember } from '../src/lib/meal-attendance.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}

const member = (id: string, group: string, created: string, history: AttendanceMember['history'] = []): AttendanceMember => ({
  id, name: id, group, status: history.at(-1)?.status ?? 'ACTIVE', createdDate: created,
  history: [{ status: 'ACTIVE', date: created }, ...history],
});

// Mon 9 Nov 2026 .. Sun 15 Nov 2026. Mon-Fri programme, live since 8 Nov.
const base: AttendanceInput = {
  from: '2026-11-09', to: '2026-11-15', today: '2026-11-15',
  programme: { startDate: '2026-11-09', endDate: null, weekdays: [1, 2, 3, 4, 5], liveSince: '2026-11-08' },
  slotIds: ['L'],
  members: [
    member('ama', 'Basic 1', '2026-11-01'),
    member('kojo', 'Basic 1', '2026-11-01'),
    member('efua', 'Basic 2', '2026-11-11'), // added mid-week, after go-live
    member('yaw', 'Basic 2', '2026-11-01', [{ status: 'INACTIVE', date: '2026-11-11' }]), // left on Wednesday
  ],
  servings: [
    // Mon: Ama, Kojo, Yaw. Tue: Ama, Yaw. Wed: nobody (school closed). Thu: Ama, Efua. Fri: Ama, Kojo, Efua.
    ...['ama', 'kojo', 'yaw'].map((m) => ({ memberId: m, date: '2026-11-09', slotId: 'L' })),
    ...['ama', 'yaw'].map((m) => ({ memberId: m, date: '2026-11-10', slotId: 'L' })),
    ...['ama', 'efua'].map((m) => ({ memberId: m, date: '2026-11-12', slotId: 'L' })),
    ...['ama', 'kojo', 'efua'].map((m) => ({ memberId: m, date: '2026-11-13', slotId: 'L' })),
  ],
  withMarks: true,
};

console.log('\nDays');
check('dates run inclusive', datesBetween('2026-11-09', '2026-11-15').length === 7 && datesBetween('2026-11-10', '2026-11-09').length === 0);
check('ISO weekdays: 9 Nov 2026 is a Monday, 15th a Sunday', isoWeekday('2026-11-09') === 1 && isoWeekday('2026-11-15') === 7);
const r = buildAttendance(base);
const kinds = r.days.map((d) => d.kind).join(',');
check('a serving day with no meal at all is not counted', r.days[2].kind === 'NO_MEALS', kinds);
check('the weekend is off', r.days[5].kind === 'OFF' && r.days[6].kind === 'OFF', kinds);
check('four counted days', r.totals.countedDays === 4 && r.totals.noMealDays === 1, JSON.stringify(r.totals));

console.log('\nWho was expected');
const by = (id: string) => r.people.find((p) => p.memberId === id)!;
check('Ama ate every counted day', by('ama').served === 4 && by('ama').missed === 0 && by('ama').rate === 100);
check('Kojo missed Tuesday and Thursday', by('kojo').expected === 4 && by('kojo').missed === 2 && by('kojo').marks === 'YN NY  ', `"${by('kojo').marks}"`);
check('Efua, added on Wednesday, is expected from then on', by('efua').expected === 2 && by('efua').missed === 0 && by('efua').marks === '.. YY  ', `"${by('efua').marks}"`);
check('Yaw, who left on Wednesday, is not expected after', by('yaw').expected === 2 && by('yaw').missed === 0 && by('yaw').marks === 'YY ..  ', `"${by('yaw').marks}"`);
check('the day totals', r.days[0].expected === 3 && r.days[0].served === 3 && r.days[1].missed === 1 && r.days[3].missed === 1);
check('the whole adds up', r.totals.served === 10 && r.totals.expected === 12 && r.totals.missed === 2 && r.totals.rate === 83, JSON.stringify(r.totals));
const b1 = r.groups.find((g) => g.group === 'Basic 1')!;
check('per class', b1.people === 2 && b1.expected === 8 && b1.missed === 2 && r.groups.reduce((n, g) => n + g.missed, 0) === r.totals.missed);
check('most missed first', r.people[0].memberId === 'kojo');
check('last ate', by('kojo').lastAte === '2026-11-13' && by('yaw').lastAte === '2026-11-10');

console.log('\nOn the list at go-live');
const late = buildAttendance({ ...base, members: [member('kofi', 'Basic 1', '2026-11-12')], programme: { ...base.programme, liveSince: '2026-11-12' } });
check('added before going live (same day): expected from the start date', late.people[0]?.expected === 4 && late.people[0]?.served === 0, JSON.stringify(late.people[0]));
check('nobody ate at all, so never ate is 1', late.totals.neverAte === 1);

console.log('\nToday and the rules changing');
const today = buildAttendance({ ...base, from: '2026-11-13', to: '2026-11-13', today: '2026-11-13', servings: [] });
check('today with nothing served yet does not count', today.days[0].kind === 'NOT_YET' && today.totals.expected === 0 && today.people.length === 0);
const weekend = buildAttendance({ ...base, servings: [...base.servings, { memberId: 'ama', date: '2026-11-14', slotId: 'L' }] });
check('a meal served on a day now off still counts', weekend.days[5].kind === 'SERVED' && weekend.days[5].served === 1 && weekend.days[5].expected === 3, JSON.stringify(weekend.days[5]));
const reversed = buildAttendance({ ...base, from: '2026-11-16', to: '2026-11-20', today: '2026-11-15' });
check('days to come are future and count nothing', reversed.days.every((d) => d.kind === 'FUTURE') && reversed.totals.expected === 0);

console.log('\nTwo meals a day');
const two = buildAttendance({
  ...base,
  slotIds: ['B', 'L'],
  members: [member('ama', 'Basic 1', '2026-11-01')],
  servings: [
    { memberId: 'ama', date: '2026-11-09', slotId: 'B' },
    { memberId: 'ama', date: '2026-11-09', slotId: 'L' },
    { memberId: 'ama', date: '2026-11-10', slotId: 'L' },
    { memberId: 'ama', date: '2026-11-10', slotId: 'L' }, // the same meal twice is one meal
    { memberId: 'x', date: '2026-11-10', slotId: 'S' }, // another slot is not reported
  ],
});
check('meals are counted per meal', two.mealsPerDay === 2 && two.totals.expected === 4 && two.totals.served === 3, JSON.stringify(two.totals));
check('one of two is "some"', two.people[0].marks?.startsWith('YP') === true, `"${two.people[0].marks}"`);

console.log('\nLong stretches');
const long = buildAttendance({ ...base, from: '2026-09-01', to: '2026-11-15' });
check('no register marks past 62 days', long.people.every((p) => p.marks === undefined) && long.totals.served === 10);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
