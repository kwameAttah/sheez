/**
 * The Parents page: every parent (one per phone number) with the children
 * they are linked to, worked out from the members' own guardian lists.
 * Pure: no Firestore, no clock.
 *
 * The members are the source of truth, not `mp_guardians`: a member's
 * `guardians` list is what the serving list, the payments and the WhatsApp
 * lookup act on, and it carries the name each child's record was given, which
 * is how one number saved under two names is found.
 */
import { nameKey } from './member-import.js';

export interface ParentsProgrammeIn {
  id: string;
  name: string;
  institutionName: string;
  status: string;
  /** Parents pay (a school). A company programme has no parents to link. */
  guardianPays: boolean;
}

export interface ParentsGuardianIn {
  name: string;
  phone: string;
  primary: boolean;
}

export interface ParentsMemberIn {
  id: string;
  programmeId: string;
  name: string;
  group: string;
  externalId: string | null;
  status: string;
  notes: string;
  guardians: ParentsGuardianIn[];
  /** Their face as the scanner app enrolled it. Absent when not enrolled. */
  face?: ChildFace | null;
}

export interface ParentsBalanceIn {
  advanceCents: number;
  arrearsCents: number;
  refundHeldCents: number;
  /** The day of the last meal recorded for them (YYYY-MM-DD), if any. */
  lastServedDate?: string | null;
}

/** A face enrolled with the scanner app: when, and how many captures. */
export interface ChildFace {
  enrolledAt: string | null;
  captures: number;
}

/** What the scanner knows about a child, and when they last ate. */
export interface ChildScan {
  faceEnrolled: boolean;
  faceEnrolledAt: string | null;
  faceCaptures: number;
  lastServedDate: string | null;
}

export interface ParentChild extends ChildScan {
  id: string;
  programmeId: string;
  programmeName: string;
  institutionName: string;
  name: string;
  group: string;
  externalId: string | null;
  status: string;
  notes: string;
  /** Everyone linked to this child, the main parent first. */
  guardians: ParentsGuardianIn[];
  /** This parent is the child's main parent (the one who gets cards and asks). */
  isMain: boolean;
  advanceCents: number;
  arrearsCents: number;
  refundHeldCents: number;
}

export interface ParentEntry {
  /** The phone's digits, the same id as `mp_guardians`. */
  guardianId: string;
  phone: string;
  name: string;
  /** Other names the same number was saved under on other children. */
  otherNames: string[];
  children: ParentChild[];
  activeChildren: number;
  /** Every child linked to this number has left. */
  allLeft: boolean;
}

export interface NoParentChild extends ChildScan {
  id: string;
  programmeId: string;
  programmeName: string;
  institutionName: string;
  name: string;
  group: string;
  externalId: string | null;
  notes: string;
}

/** One row of the Children view: the child, with their main parent. */
export interface ChildEntry extends ChildScan {
  id: string;
  programmeId: string;
  programmeName: string;
  institutionName: string;
  name: string;
  group: string;
  externalId: string | null;
  status: string;
  notes: string;
  /** Everyone linked to this child, the main parent first. */
  guardians: ParentsGuardianIn[];
  advanceCents: number;
  arrearsCents: number;
  refundHeldCents: number;
}

export interface ParentsView {
  parents: ParentEntry[];
  /** Every child on every programme, once each, whoever pays. */
  children: ChildEntry[];
  /** Children still on a parent-paid programme with no parent number at all. */
  noParent: NoParentChild[];
  programmes: Array<{ id: string; name: string; institutionName: string; status: string; guardianPays: boolean }>;
}

const ZERO: ParentsBalanceIn = { advanceCents: 0, arrearsCents: 0, refundHeldCents: 0 };
const digits = (phone: string) => phone.replace(/\D/g, '');

/** The guardians in the order a person reads them: the main parent first. */
function ordered(gs: ParentsGuardianIn[]): ParentsGuardianIn[] {
  return [...gs].sort((a, b) => Number(b.primary) - Number(a.primary));
}

export function buildParents(input: {
  programmes: ParentsProgrammeIn[];
  members: ParentsMemberIn[];
  balances: Map<string, ParentsBalanceIn>;
}): ParentsView {
  const progs = new Map(input.programmes.map((p) => [p.id, p]));
  const byPhone = new Map<
    string,
    { phone: string; children: ParentChild[]; names: Array<{ name: string; primary: boolean }> }
  >();
  const noParent: NoParentChild[] = [];
  const children: ChildEntry[] = [];

  for (const m of input.members) {
    const p = progs.get(m.programmeId);
    const programmeName = p?.name ?? '';
    const institutionName = p?.institutionName ?? '';
    const gs = ordered((m.guardians ?? []).filter((g) => g && digits(g.phone ?? '').length > 0));
    const money = input.balances.get(m.id) ?? ZERO;
    const scan: ChildScan = {
      faceEnrolled: !!m.face,
      faceEnrolledAt: m.face?.enrolledAt ?? null,
      faceCaptures: m.face?.captures ?? 0,
      lastServedDate: money.lastServedDate ?? null,
    };
    children.push({
      id: m.id,
      programmeId: m.programmeId,
      programmeName,
      institutionName,
      name: m.name,
      group: m.group,
      externalId: m.externalId ?? null,
      status: m.status,
      notes: m.notes ?? '',
      guardians: gs,
      advanceCents: Number(money.advanceCents ?? 0),
      arrearsCents: Number(money.arrearsCents ?? 0),
      refundHeldCents: Number(money.refundHeldCents ?? 0),
      ...scan,
    });
    if (gs.length === 0) {
      if (m.status === 'ACTIVE' && p?.guardianPays) {
        noParent.push({
          id: m.id,
          programmeId: m.programmeId,
          programmeName,
          institutionName,
          name: m.name,
          group: m.group,
          externalId: m.externalId ?? null,
          notes: m.notes ?? '',
          ...scan,
        });
      }
      continue;
    }
    const bal = money;
    for (const g of gs) {
      const id = digits(g.phone);
      let entry = byPhone.get(id);
      if (!entry) {
        entry = { phone: g.phone, children: [], names: [] };
        byPhone.set(id, entry);
      }
      // One child, one row, even if a list put the same number on it twice.
      if (entry.children.some((c) => c.id === m.id)) continue;
      entry.names.push({ name: (g.name ?? '').trim(), primary: g.primary });
      entry.children.push({
        id: m.id,
        programmeId: m.programmeId,
        programmeName,
        institutionName,
        name: m.name,
        group: m.group,
        externalId: m.externalId ?? null,
        status: m.status,
        notes: m.notes ?? '',
        guardians: gs,
        isMain: g.primary,
        advanceCents: Number(bal.advanceCents ?? 0),
        arrearsCents: Number(bal.arrearsCents ?? 0),
        refundHeldCents: Number(bal.refundHeldCents ?? 0),
        ...scan,
      });
    }
  }
  // Current children first, then by class and name, as a register reads.
  children.sort(
    (a, b) =>
      Number(b.status === 'ACTIVE') - Number(a.status === 'ACTIVE') ||
      a.group.localeCompare(b.group, undefined, { numeric: true }) ||
      a.name.localeCompare(b.name) ||
      a.programmeName.localeCompare(b.programmeName),
  );

  const parents: ParentEntry[] = [];
  for (const [guardianId, e] of byPhone) {
    const name = pickName(e.names);
    const seen = new Set([nameKey(name)]);
    const otherNames: string[] = [];
    for (const n of e.names) {
      const k = nameKey(n.name);
      if (!k || seen.has(k)) continue;
      seen.add(k);
      otherNames.push(n.name);
    }
    const children = e.children.sort(
      (a, b) =>
        Number(b.status === 'ACTIVE') - Number(a.status === 'ACTIVE') ||
        a.name.localeCompare(b.name) ||
        a.programmeName.localeCompare(b.programmeName),
    );
    const activeChildren = children.filter((c) => c.status === 'ACTIVE').length;
    parents.push({
      guardianId,
      phone: e.phone,
      name,
      otherNames,
      children,
      activeChildren,
      allLeft: activeChildren === 0,
    });
  }
  // By name; a parent with no name at all goes last, by number.
  parents.sort((a, b) => {
    if (!a.name !== !b.name) return a.name ? -1 : 1;
    return nameKey(a.name).localeCompare(nameKey(b.name)) || a.phone.localeCompare(b.phone);
  });
  noParent.sort(
    (a, b) => a.programmeName.localeCompare(b.programmeName) || a.group.localeCompare(b.group) || a.name.localeCompare(b.name),
  );

  return {
    parents,
    children,
    noParent,
    programmes: input.programmes.map((p) => ({
      id: p.id,
      name: p.name,
      institutionName: p.institutionName,
      status: p.status,
      guardianPays: p.guardianPays,
    })),
  };
}

/**
 * The name to show for a number: the one most of its children's records use;
 * on a tie, the one given where they are the main parent; then the first.
 */
export function pickName(names: Array<{ name: string; primary: boolean }>): string {
  const tally = new Map<string, { name: string; count: number; primary: boolean; first: number }>();
  names.forEach((n, i) => {
    const k = nameKey(n.name);
    if (!k) return;
    const t = tally.get(k);
    if (t) {
      t.count++;
      t.primary = t.primary || n.primary;
    } else {
      tally.set(k, { name: n.name, count: 1, primary: n.primary, first: i });
    }
  });
  const best = [...tally.values()].sort(
    (a, b) => b.count - a.count || Number(b.primary) - Number(a.primary) || a.first - b.first,
  )[0];
  return best?.name ?? '';
}
