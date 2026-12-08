/**
 * Meal programmes: who ate and who did not, over any stretch of days. Pure: no
 * clock, no Firestore. `meal-attendance.service.ts` reads the records and calls
 * `buildAttendance`; the test drives it with fixed dates.
 *
 * A day is COUNTED only when meals were actually served on it. A serving day
 * on which nobody at all was recorded is shown as "no meals recorded" (a
 * holiday, the school closed, the canteen shut) and nobody is marked absent for
 * it: there is no holiday calendar, and marking a whole school absent for a
 * public holiday would bury the children who really missed a meal.
 *
 * A person is EXPECTED on a counted day when they were on the programme that
 * day. Someone on the list when the programme went live is expected from its
 * start date; someone added later, from the day they were added; someone who
 * left, until they left. A person who was served is always expected that day,
 * so a meal is never shown as eaten by someone "not on the list".
 */

export type DayKind =
  /** Meals were served: the day counts. */
  | 'SERVED'
  /** A serving day, past, with no meal recorded for anyone. Not counted. */
  | 'NO_MEALS'
  /** Today, and nothing recorded yet. Not counted. */
  | 'NOT_YET'
  /** Not one of the programme's serving days. */
  | 'OFF'
  /** Before the programme started or after it ended. */
  | 'OUTSIDE'
  | 'FUTURE';

export interface AttendanceMember {
  id: string;
  name: string;
  group: string;
  status: 'ACTIVE' | 'INACTIVE';
  /** YYYY-MM-DD the record was created. */
  createdDate: string | null;
  /** Status changes, oldest first, by the day they happened. */
  history: Array<{ status: 'ACTIVE' | 'INACTIVE'; date: string }>;
}

export interface AttendanceServing {
  memberId: string;
  date: string;
  slotId: string;
}

export interface AttendanceInput {
  from: string;
  to: string;
  today: string;
  programme: {
    startDate: string;
    endDate: string | null;
    /** ISO weekdays, 1 = Monday. */
    weekdays: number[];
    /** The day it went live, or null while a draft. */
    liveSince: string | null;
  };
  /** The meal slots being reported on (one, or all of the programme's). */
  slotIds: string[];
  members: AttendanceMember[];
  /** ACTIVE servings only: a reversed meal was not eaten. */
  servings: AttendanceServing[];
  /** Per-person day marks for the register grid. */
  withMarks: boolean;
}

export interface AttendanceDay {
  date: string;
  kind: DayKind;
  served: number;
  expected: number;
  missed: number;
}

export interface AttendanceTally {
  served: number;
  expected: number;
  missed: number;
  /** Whole per cent, or null when nothing was expected. */
  rate: number | null;
}

export interface AttendancePerson extends AttendanceTally {
  memberId: string;
  name: string;
  group: string;
  status: 'ACTIVE' | 'INACTIVE';
  /** The last counted day they ate, in the period. */
  lastAte: string | null;
  /**
   * One character per day of `days`: Y ate every meal, P ate some, N ate none,
   * '.' not on the programme that day, ' ' the day did not count.
   */
  marks?: string;
}

export interface AttendanceReport {
  from: string;
  to: string;
  mealsPerDay: number;
  days: AttendanceDay[];
  totals: AttendanceTally & {
    countedDays: number;
    noMealDays: number;
    people: number;
    neverMissed: number;
    neverAte: number;
  };
  groups: Array<AttendanceTally & { group: string; people: number }>;
  people: AttendancePerson[];
}

export const MAX_ATTENDANCE_DAYS = 366;
export const MAX_MARK_DAYS = 62;

const DATE = /^\d{4}-\d{2}-\d{2}$/;

export function isoWeekday(date: string): number {
  return ((new Date(`${date}T00:00:00Z`).getUTCDay() + 6) % 7) + 1;
}

/** Every date from [from] to [to], inclusive. */
export function datesBetween(from: string, to: string): string[] {
  if (!DATE.test(from) || !DATE.test(to) || from > to) return [];
  const out: string[] = [];
  const d = new Date(`${from}T00:00:00Z`);
  const end = new Date(`${to}T00:00:00Z`);
  while (d <= end && out.length <= MAX_ATTENDANCE_DAYS) {
    out.push(d.toISOString().slice(0, 10));
    d.setUTCDate(d.getUTCDate() + 1);
  }
  return out;
}

export const rateOf = (served: number, expected: number): number | null =>
  expected > 0 ? Math.round((Math.min(served, expected) / expected) * 100) : null;

/** The day a person is expected from (see the file comment). */
export function joinDate(m: AttendanceMember, programme: AttendanceInput['programme'], firstServed: string | null): string {
  let join = m.createdDate ?? programme.startDate;
  // On the list when the programme went live: expected from its first day.
  if (programme.liveSince && m.createdDate && m.createdDate <= programme.liveSince) join = programme.startDate;
  if (join < programme.startDate) join = programme.startDate;
  if (firstServed && firstServed < join) join = firstServed;
  return join;
}

/** On the programme on [date]: joined by then, and the last status change by then is not "left". */
export function onProgramme(m: AttendanceMember, date: string, join: string): boolean {
  if (date < join) return false;
  let status: 'ACTIVE' | 'INACTIVE' = 'ACTIVE';
  for (const h of m.history) {
    if (h.date > date) break;
    status = h.status;
  }
  return status === 'ACTIVE';
}

export function buildAttendance(input: AttendanceInput): AttendanceReport {
  const dates = datesBetween(input.from, input.to);
  const slots = new Set(input.slotIds);
  const perDay = Math.max(1, slots.size);
  const p = input.programme;

  // memberId → date → meals eaten (distinct slots)
  const ate = new Map<string, Map<string, Set<string>>>();
  const servedOnDay = new Map<string, number>();
  const firstServed = new Map<string, string>();
  for (const s of input.servings) {
    if (!slots.has(s.slotId)) continue;
    let byDate = ate.get(s.memberId);
    if (!byDate) ate.set(s.memberId, (byDate = new Map()));
    let set = byDate.get(s.date);
    if (!set) byDate.set(s.date, (set = new Set()));
    if (!set.has(s.slotId)) {
      set.add(s.slotId);
      servedOnDay.set(s.date, (servedOnDay.get(s.date) ?? 0) + 1);
    }
    const f = firstServed.get(s.memberId);
    if (!f || s.date < f) firstServed.set(s.memberId, s.date);
  }

  const days: AttendanceDay[] = dates.map((date) => {
    let kind: DayKind;
    if (date > input.today) kind = 'FUTURE';
    else if ((servedOnDay.get(date) ?? 0) > 0) kind = 'SERVED';
    else if (date < p.startDate || (p.endDate && date > p.endDate)) kind = 'OUTSIDE';
    else if (!p.weekdays.includes(isoWeekday(date))) kind = 'OFF';
    else kind = date === input.today ? 'NOT_YET' : 'NO_MEALS';
    return { date, kind, served: 0, expected: 0, missed: 0 };
  });

  const withMarks = input.withMarks && dates.length <= MAX_MARK_DAYS;
  const people: AttendancePerson[] = [];
  for (const m of input.members) {
    const meals = ate.get(m.id);
    const join = joinDate(m, p, firstServed.get(m.id) ?? null);
    let served = 0;
    let expected = 0;
    let lastAte: string | null = null;
    let marks = '';
    days.forEach((day) => {
      if (day.kind !== 'SERVED') {
        marks += ' ';
        return;
      }
      const eaten = meals?.get(day.date)?.size ?? 0;
      if (!(eaten > 0 || onProgramme(m, day.date, join))) {
        marks += '.';
        return;
      }
      served += eaten;
      expected += perDay;
      day.served += eaten;
      day.expected += perDay;
      if (eaten > 0) lastAte = day.date;
      marks += eaten >= perDay ? 'Y' : eaten > 0 ? 'P' : 'N';
    });
    if (expected === 0) continue;
    people.push({
      memberId: m.id,
      name: m.name,
      group: m.group,
      status: m.status,
      served,
      expected,
      missed: expected - served,
      rate: rateOf(served, expected),
      lastAte,
      ...(withMarks ? { marks } : {}),
    });
  }
  for (const d of days) d.missed = d.expected - d.served;

  people.sort(
    (a, b) =>
      b.missed - a.missed ||
      a.group.localeCompare(b.group, undefined, { numeric: true }) ||
      a.name.localeCompare(b.name),
  );

  const byGroup = new Map<string, AttendanceTally & { group: string; people: number }>();
  for (const x of people) {
    const g = byGroup.get(x.group) ?? { group: x.group, people: 0, served: 0, expected: 0, missed: 0, rate: null };
    g.people++;
    g.served += x.served;
    g.expected += x.expected;
    g.missed += x.missed;
    byGroup.set(x.group, g);
  }
  const groups = [...byGroup.values()]
    .map((g) => ({ ...g, rate: rateOf(g.served, g.expected) }))
    .sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }));

  const served = people.reduce((n, x) => n + x.served, 0);
  const expected = people.reduce((n, x) => n + x.expected, 0);
  return {
    from: input.from,
    to: input.to,
    mealsPerDay: perDay,
    days,
    totals: {
      served,
      expected,
      missed: expected - served,
      rate: rateOf(served, expected),
      countedDays: days.filter((d) => d.kind === 'SERVED').length,
      noMealDays: days.filter((d) => d.kind === 'NO_MEALS').length,
      people: people.length,
      neverMissed: people.filter((x) => x.missed === 0).length,
      neverAte: people.filter((x) => x.served === 0).length,
    },
    groups,
    people,
  };
}
