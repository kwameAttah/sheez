import type { Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import {
  MAX_ATTENDANCE_DAYS,
  buildAttendance,
  datesBetween,
  type AttendanceMember,
  type AttendanceServing,
} from '../lib/meal-attendance.js';
import { groupKey } from '../lib/member-import.js';
import { AppError } from '../middleware/errorHandler.js';
import { todayInAccra } from './meal-serving.service.js';

/**
 * Meal programmes: the attendance report (who ate, who did not) for one
 * programme over a day, a week, a month or any stretch up to a year. Read-only
 * and worked out on read, like the dashboard: nothing is stored.
 *
 * Reads: the programme, its members (by `programmeId`) and its servings by
 * `dayKey` in batches of 30 days (`in` on a single field), so no index deploy
 * and only the days asked for are read. The rules are in lib/meal-attendance.ts.
 */

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const day = (t?: Timestamp | null) => (t && typeof t.toDate === 'function' ? t.toDate().toISOString().slice(0, 10) : null);

export const mealAttendanceService = {
  async report(
    programmeId: string,
    input: { from: string; to: string; slotId?: string | null; group?: string | null },
    opts: { today?: string } = {},
  ) {
    const { from, to } = input;
    if (!DATE.test(from) || !DATE.test(to)) throw new AppError(400, 'Choose the dates to report on');
    if (from > to) throw new AppError(400, 'The start date is after the end date');
    const dates = datesBetween(from, to);
    if (dates.length > MAX_ATTENDANCE_DAYS) throw new AppError(400, 'Report on a year or less at a time');

    const root = getTenantRoot();
    const snap = await root.collection('mp_programmes').doc(programmeId).get();
    if (!snap.exists) throw new AppError(404, 'Programme not found');
    const p = snap.data() as any;
    const slots = ((p.slots ?? []) as Array<{ id: string; name: string }>).map((s) => ({ id: s.id, name: s.name }));
    if (input.slotId && !slots.some((s) => s.id === input.slotId)) throw new AppError(400, 'That meal is not on this programme');
    const slotIds = input.slotId ? [input.slotId] : slots.map((s) => s.id);
    const today = opts.today ?? todayInAccra();

    const past = dates.filter((d) => d <= today);
    const servingReads: Array<Promise<FirebaseFirestore.QuerySnapshot>> = [];
    for (let i = 0; i < past.length; i += 30) {
      const keys = past.slice(i, i + 30).map((d) => `${programmeId}__${d}`);
      servingReads.push(root.collection('mp_servings').where('dayKey', 'in', keys).get());
    }
    const [memberSnap, ...servingSnaps] = await Promise.all([
      root.collection('mp_members').where('programmeId', '==', programmeId).get(),
      ...servingReads,
    ]);

    const servings: AttendanceServing[] = [];
    for (const s of servingSnaps) {
      for (const d of s.docs) {
        const x = d.data() as any;
        if (x.status !== 'ACTIVE') continue;
        servings.push({ memberId: x.memberId, date: x.date, slotId: x.slotId });
      }
    }
    const everyone: AttendanceMember[] = memberSnap.docs.map((d) => {
      const m = d.data() as any;
      const history = ((m.statusHistory ?? []) as Array<{ status: 'ACTIVE' | 'INACTIVE'; at?: Timestamp }>)
        .map((h) => ({ status: h.status, date: day(h.at) ?? '' }))
        .filter((h) => h.date)
        .sort((a, b) => a.date.localeCompare(b.date));
      return {
        id: d.id,
        name: m.name ?? '',
        group: m.group ?? '',
        status: m.status === 'INACTIVE' ? 'INACTIVE' : 'ACTIVE',
        createdDate: day(m.createdAt) ?? history[0]?.date ?? null,
        history,
      };
    });

    // One class: only its people are counted, but a day still counts when
    // anyone in the programme ate, so a class out on a trip shows as absent
    // rather than the day vanishing.
    const gk = input.group ? groupKey(input.group) : '';
    const members = gk ? everyone.filter((m) => groupKey(m.group) === gk) : everyone;
    const report = buildAttendance({
      from,
      to,
      today,
      programme: {
        startDate: p.startDate ?? from,
        endDate: p.endDate ?? null,
        weekdays: p.weekdays ?? [1, 2, 3, 4, 5],
        liveSince: day(p.goLive?.signedOffAt),
      },
      slotIds,
      members,
      servings,
      withMarks: true,
    });
    return {
      programme: {
        id: programmeId,
        name: p.name ?? '',
        institutionName: p.institutionName ?? '',
        institutionType: p.institutionType ?? 'SCHOOL',
        status: p.status ?? 'DRAFT',
        startDate: p.startDate ?? '',
        endDate: p.endDate ?? null,
      },
      slots,
      slotId: input.slotId ?? null,
      group: input.group ?? null,
      allGroups: [...new Set(everyone.filter((m) => m.status === 'ACTIVE').map((m) => m.group))].sort((a, b) =>
        a.localeCompare(b, undefined, { numeric: true }),
      ),
      today,
      ...report,
    };
  },
};
