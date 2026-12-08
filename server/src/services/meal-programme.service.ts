import crypto from 'crypto';
import { FieldValue, Timestamp, type WriteBatch } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { normalizeGhanaPhoneToE164 } from '../lib/phone.js';
import {
  cleanText,
  groupKey,
  nameKey,
  planImport,
  resolveImport,
  type ExistingMember,
  type ImportPlan,
  type ImportRowInput,
  type MissingDecision,
  type RowDecision,
} from '../lib/member-import.js';
import { AppError } from '../middleware/errorHandler.js';
import { buildParents, type ParentsBalanceIn } from '../lib/meal-parents.js';

/**
 * Meal programmes, step 2 of docs/prd/meal-programmes-prd.md: the schools and
 * companies a store feeds, each arrangement's rules, the people who eat and the
 * guardians who pay for them, and the list upload that keeps them current.
 *
 * OFF BY DEFAULT (`meal_programmes` platform feature). Nothing here charges,
 * serves or posts anything: this step is the register. Serving and balances
 * (step 3) and payments (step 4) read what is set up here.
 *
 * Data, all under the tenant and all single-field queries (no index deploy):
 *   mp_institutions/{id}   the school or company
 *   mp_programmes/{id}     one feeding arrangement, its slots, prices and rules
 *   mp_members/{id}        a pupil or employee on ONE programme
 *   mp_guardians/{digits}  a payer, keyed by phone, linked to their children
 *   mp_imports/{id}        the history of every list upload
 *
 * Children's names and guardians' numbers: clients cannot read `mp_*` directly
 * (firestore.rules); everything goes through /api/meal-programmes behind
 * `meal_programmes.view`.
 */

export const MEAL_PROGRAMMES_FEATURE_KEY = 'meal_programmes';

export type InstitutionType = 'SCHOOL' | 'COMPANY';
export type ProgrammeStatus = 'DRAFT' | 'ACTIVE' | 'ENDED';
export type CountBasis = 'CHECK_IN' | 'ORDER';
export type ChargeTrigger = 'COLLECTED' | 'ORDERED_AT_CUTOFF' | 'GUARANTEED_MINIMUM';
export type Payer = 'GUARDIAN' | 'INSTITUTION';
export type BillingInterval = 'WEEK' | 'MONTH' | 'TERM';
export type MemberStatus = 'ACTIVE' | 'INACTIVE';

export interface Actor {
  id: string;
  name: string;
}

interface SlotPrice {
  /** YYYY-MM-DD. The price applies from this day until a later entry. */
  effectiveFrom: string;
  priceCents: number;
}
interface Slot {
  id: string;
  name: string;
  prices: SlotPrice[];
}

interface InstitutionDoc {
  name: string;
  nameLower: string;
  type: InstitutionType;
  site: string;
  contactName: string;
  contactPhone: string;
  contactEmail: string;
  billingName: string;
  billingAddress: string;
  isActive: boolean;
  createdAt?: Timestamp;
  updatedAt?: Timestamp;
}

interface ProgrammeDoc {
  institutionId: string;
  institutionName: string;
  institutionType: InstitutionType;
  name: string;
  status: ProgrammeStatus;
  startDate: string;
  endDate: string | null;
  /** ISO weekdays served, 1 = Monday. */
  weekdays: number[];
  slots: Slot[];
  countBasis: CountBasis;
  chargeTrigger: ChargeTrigger;
  payer: Payer;
  allowAdvance: boolean;
  allowArrears: boolean;
  billingInterval: BillingInterval;
  /** HH:MM, for programmes counted by order. */
  cutoffTime: string | null;
  /** The cut-off falls this many days before the serving day (0 = same day). */
  cutoffDaysBefore?: number;
  /** Per day and slot, for the GUARANTEED_MINIMUM charge rule. */
  guaranteedMinimum?: number;
  /** The standing menu staff order from (programmes counted by order). */
  dishes?: Array<{ id: string; name: string; active: boolean }>;
  dormantAfterDays: number;
  goLive: { signedOffAt: Timestamp; signedOffBy: Actor } | null;
  /** Set when this programme was made with Duplicate. Nothing reads it but the screen. */
  copiedFrom?: { programmeId: string; name: string } | null;
  createdAt?: Timestamp;
  updatedAt?: Timestamp;
}

interface MemberGuardian {
  guardianId: string;
  name: string;
  phone: string;
  primary: boolean;
}

interface MemberDoc {
  programmeId: string;
  institutionId: string;
  name: string;
  nameLower: string;
  group: string;
  groupKey: string;
  externalId: string | null;
  status: MemberStatus;
  statusHistory: Array<{ status: MemberStatus; at: Timestamp; by: Actor; reason: string }>;
  guardians: MemberGuardian[];
  /** Mirrors `guardians[].phone` so a number can be found with array-contains. */
  guardianPhones: string[];
  notes: string;
  /**
   * The same child or employee across programmes: a record copied from another
   * programme carries the id of the first record (and the first one gets it on
   * the copy). Only the card check reads it, so a card can follow its owner.
   */
  personId?: string;
  copiedFrom?: { programmeId: string; memberId: string } | null;
  createdAt?: Timestamp;
  updatedAt?: Timestamp;
}

interface GuardianDoc {
  name: string;
  phone: string;
  memberIds: string[];
  createdAt?: Timestamp;
  updatedAt?: Timestamp;
}

const root = () => getTenantRoot();
const institutions = () => root().collection('mp_institutions');
const programmes = () => root().collection('mp_programmes');
const members = () => root().collection('mp_members');
const guardians = () => root().collection('mp_guardians');
const imports = () => root().collection('mp_imports');

const iso = (t?: Timestamp | null) => (t ? t.toDate().toISOString() : null);
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const guardianIdFor = (e164: string) => e164.replace(/\D/g, '');

function institutionDto(id: string, d: InstitutionDoc) {
  return {
    id,
    name: d.name,
    type: d.type,
    site: d.site ?? '',
    contactName: d.contactName ?? '',
    contactPhone: d.contactPhone ?? '',
    contactEmail: d.contactEmail ?? '',
    billingName: d.billingName ?? '',
    billingAddress: d.billingAddress ?? '',
    isActive: d.isActive !== false,
  };
}

/** The price of a slot on a given day: the latest entry not after it. */
export function slotPriceOn(slot: Slot, day: string): number | null {
  const applicable = [...(slot.prices ?? [])]
    .filter((p) => p.effectiveFrom <= day)
    .sort((a, b) => a.effectiveFrom.localeCompare(b.effectiveFrom));
  return applicable.length ? applicable[applicable.length - 1].priceCents : null;
}

function programmeDto(id: string, d: ProgrammeDoc, today = new Date().toISOString().slice(0, 10)) {
  return {
    id,
    institutionId: d.institutionId,
    institutionName: d.institutionName,
    institutionType: d.institutionType,
    name: d.name,
    status: d.status,
    startDate: d.startDate,
    endDate: d.endDate ?? null,
    weekdays: d.weekdays ?? [1, 2, 3, 4, 5],
    slots: (d.slots ?? []).map((s) => ({
      id: s.id,
      name: s.name,
      prices: s.prices ?? [],
      currentPriceCents: slotPriceOn(s, today),
    })),
    countBasis: d.countBasis,
    chargeTrigger: d.chargeTrigger,
    payer: d.payer,
    allowAdvance: d.allowAdvance !== false,
    allowArrears: d.allowArrears !== false,
    billingInterval: d.billingInterval,
    cutoffTime: d.cutoffTime ?? null,
    cutoffDaysBefore: d.cutoffDaysBefore ?? 0,
    guaranteedMinimum: d.guaranteedMinimum ?? 0,
    dishes: (d.dishes ?? []).map((x) => ({ id: x.id, name: x.name, active: x.active !== false })),
    dormantAfterDays: d.dormantAfterDays ?? 30,
    signedOffAt: iso(d.goLive?.signedOffAt),
    signedOffBy: d.goLive?.signedOffBy?.name ?? null,
    copiedFromName: d.copiedFrom?.name ?? null,
  };
}

function memberDto(id: string, d: MemberDoc) {
  return {
    id,
    programmeId: d.programmeId,
    name: d.name,
    group: d.group,
    externalId: d.externalId ?? null,
    status: d.status,
    guardians: (d.guardians ?? []).map((g) => ({
      guardianId: g.guardianId,
      name: g.name,
      phone: g.phone,
      primary: g.primary === true,
    })),
    notes: d.notes ?? '',
    statusHistory: (d.statusHistory ?? []).map((h) => ({
      status: h.status,
      at: iso(h.at),
      by: h.by?.name ?? '',
      reason: h.reason ?? '',
    })),
  };
}

async function requireInstitution(id: string) {
  const snap = await institutions().doc(id).get();
  if (!snap.exists) throw new AppError(404, 'School or company not found');
  return { ref: snap.ref, data: snap.data() as InstitutionDoc };
}
async function requireProgramme(id: string) {
  const snap = await programmes().doc(id).get();
  if (!snap.exists) throw new AppError(404, 'Programme not found');
  return { ref: snap.ref, data: snap.data() as ProgrammeDoc };
}
async function requireMember(id: string) {
  const snap = await members().doc(id).get();
  if (!snap.exists) throw new AppError(404, 'Member not found');
  return { ref: snap.ref, data: snap.data() as MemberDoc };
}

async function loadMembers(programmeId: string) {
  const snap = await members().where('programmeId', '==', programmeId).get();
  return snap.docs.map((d) => ({ id: d.id, data: d.data() as MemberDoc }));
}

const toExisting = (m: { id: string; data: MemberDoc }): ExistingMember => ({
  id: m.id,
  name: m.data.name,
  group: m.data.group,
  externalId: m.data.externalId ?? null,
  status: m.data.status,
  guardianPhones: m.data.guardianPhones ?? [],
  guardianName: m.data.guardians?.[0]?.name ?? null,
});

// ── Validation of what a programme may hold ─────────────────────────────────

export interface ProgrammeInput {
  name?: string;
  startDate?: string;
  endDate?: string | null;
  weekdays?: number[];
  slots?: Array<{ id?: string; name: string; priceCents?: number; effectiveFrom?: string }>;
  countBasis?: CountBasis;
  chargeTrigger?: ChargeTrigger;
  payer?: Payer;
  allowAdvance?: boolean;
  allowArrears?: boolean;
  billingInterval?: BillingInterval;
  cutoffTime?: string | null;
  dormantAfterDays?: number;
  cutoffDaysBefore?: number;
  guaranteedMinimum?: number;
  dishes?: Array<{ id?: string; name: string; active?: boolean }>;
}

/**
 * Merge edited slots onto the stored ones. A new price never overwrites the
 * history: it is added with its effective date, so a meal already served keeps
 * the price it was served at (finance review MP-002).
 */
function mergeSlots(current: Slot[], incoming: NonNullable<ProgrammeInput['slots']>, fallbackFrom: string): Slot[] {
  const seen = new Set<string>();
  const out: Slot[] = [];
  for (const s of incoming) {
    const name = cleanText(s.name);
    if (!name) throw new AppError(400, 'Every meal slot needs a name');
    const key = name.toLowerCase();
    if (seen.has(key)) throw new AppError(400, `"${name}" is listed twice`);
    seen.add(key);
    const prev = current.find((c) => c.id === s.id);
    const prices = [...(prev?.prices ?? [])];
    if (s.priceCents !== undefined && s.priceCents !== null) {
      if (!Number.isInteger(s.priceCents) || s.priceCents < 0) {
        throw new AppError(400, `The price for "${name}" is not valid`);
      }
      const from = s.effectiveFrom ?? fallbackFrom;
      if (!DATE.test(from)) throw new AppError(400, `The price date for "${name}" is not valid`);
      const latest = [...prices].sort((a, b) => a.effectiveFrom.localeCompare(b.effectiveFrom)).pop();
      if (!latest || latest.priceCents !== s.priceCents) {
        const same = prices.findIndex((p) => p.effectiveFrom === from);
        if (same >= 0) prices[same] = { effectiveFrom: from, priceCents: s.priceCents };
        else prices.push({ effectiveFrom: from, priceCents: s.priceCents });
      }
    }
    out.push({
      id: prev?.id ?? crypto.randomBytes(6).toString('hex'),
      name,
      prices: prices.sort((a, b) => a.effectiveFrom.localeCompare(b.effectiveFrom)),
    });
  }
  return out;
}

function validateDates(startDate: string, endDate: string | null) {
  if (!DATE.test(startDate)) throw new AppError(400, 'Choose a start date');
  if (endDate !== null && !DATE.test(endDate)) throw new AppError(400, 'The end date is not valid');
  if (endDate !== null && endDate < startDate) throw new AppError(400, 'The end date is before the start date');
}

// ── Guardians ───────────────────────────────────────────────────────────────

interface GuardianInput {
  name?: string;
  phone: string;
  primary?: boolean;
}

function normaliseGuardians(input: GuardianInput[]): MemberGuardian[] {
  const out: MemberGuardian[] = [];
  for (const g of input) {
    const e164 = normalizeGhanaPhoneToE164(cleanText(g.phone));
    if (!e164) throw new AppError(400, `"${cleanText(g.phone)}" is not a valid phone number`);
    if (out.some((x) => x.phone === e164)) continue;
    out.push({
      guardianId: guardianIdFor(e164),
      name: cleanText(g.name),
      phone: e164,
      primary: g.primary === true,
    });
  }
  // Exactly one primary payer whenever there is anyone at all.
  if (out.length > 0 && out.filter((g) => g.primary).length !== 1) {
    out.forEach((g, i) => (g.primary = i === 0));
  }
  return out;
}

/** Queue the guardian-side writes that keep `mp_guardians` in step with a member. */
function queueGuardianLinks(
  batch: WriteBatch,
  memberId: string,
  before: MemberGuardian[],
  after: MemberGuardian[],
) {
  for (const g of after) {
    batch.set(
      guardians().doc(g.guardianId),
      {
        phone: g.phone,
        ...(g.name ? { name: g.name } : {}),
        memberIds: FieldValue.arrayUnion(memberId),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
  }
  for (const g of before) {
    if (!after.some((a) => a.guardianId === g.guardianId)) {
      batch.set(
        guardians().doc(g.guardianId),
        { memberIds: FieldValue.arrayRemove(memberId), updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    }
  }
}

/** Firestore batches cap at 500 writes; a member plus two guardians is three. */
class Batcher {
  private batch = appDb().batch();
  private ops = 0;
  async touch(n: number) {
    if (this.ops + n > 400) await this.flush();
    this.ops += n;
    return this.batch;
  }
  async flush() {
    if (this.ops > 0) await this.batch.commit();
    this.batch = appDb().batch();
    this.ops = 0;
  }
}

// ── Checklist ───────────────────────────────────────────────────────────────

async function buildChecklist(id: string, p: ProgrammeDoc) {
  const all = await loadMembers(id);
  const active = all.filter((m) => m.data.status === 'ACTIVE');
  const today = new Date().toISOString().slice(0, 10);
  const priced = (p.slots ?? []).length > 0 && p.slots.every((s) => slotPriceOn(s, p.startDate > today ? p.startDate : today) !== null);
  const withoutPayer = p.payer === 'GUARDIAN' ? active.filter((m) => (m.data.guardians ?? []).length === 0).length : 0;
  const items = [
    { key: 'dates', label: 'Start date and serving days', done: DATE.test(p.startDate) && (p.weekdays ?? []).length > 0, required: true, detail: '' },
    { key: 'slots', label: 'Meal slots with a price', done: priced, required: true, detail: priced ? '' : 'Add at least one meal slot and give each a price' },
    { key: 'members', label: 'Members added', done: active.length > 0, required: true, detail: `${active.length} active` },
    {
      key: 'payers',
      label: 'Every member has a parent or guardian phone',
      done: withoutPayer === 0,
      required: p.payer === 'GUARDIAN',
      detail: withoutPayer === 0 ? '' : `${withoutPayer} without one`,
    },
    {
      key: 'cutoff',
      label: 'Order cut-off time',
      done: p.countBasis !== 'ORDER' || !!p.cutoffTime,
      required: p.countBasis === 'ORDER',
      detail: '',
    },
  ].filter((i) => i.required || i.key !== 'cutoff');
  const ready = items.every((i) => !i.required || i.done);
  return { items, ready, activeMembers: active.length, totalMembers: all.length };
}

// ── Import ──────────────────────────────────────────────────────────────────

function sanitizeRows(rows: ImportRowInput[]): ImportRowInput[] {
  if (rows.length > 5000) throw new AppError(400, 'That list is too long. Split it into files of 5,000 rows or fewer.');
  return rows.map((r, i) => ({
    row: Number.isInteger(r.row) && r.row > 0 ? r.row : i + 2,
    name: cleanText(r.name).slice(0, 120),
    group: cleanText(r.group).slice(0, 60),
    externalId: cleanText(r.externalId).slice(0, 40) || undefined,
    guardianName: cleanText(r.guardianName).slice(0, 120) || undefined,
    guardianPhone: cleanText(r.guardianPhone).slice(0, 30) || undefined,
    secondPhone: cleanText(r.secondPhone).slice(0, 30) || undefined,
  }));
}

function describePlan(plan: ImportPlan, existing: Array<{ id: string; data: MemberDoc }>) {
  const byId = new Map(existing.map((m) => [m.id, m.data]));
  return {
    counts: plan.counts,
    rows: plan.rows.map((r) => {
      const m = r.memberId ? byId.get(r.memberId) : null;
      return {
        ...r,
        // Who the row is, or may be, so the screen can show old beside new.
        member: m ? { id: r.memberId, name: m.name, group: m.group, externalId: m.externalId ?? null, status: m.status } : null,
      };
    }),
    missing: plan.missing,
  };
}

// ── Copying people from another programme ───────────────────────────────────

/**
 * A class renamed on the way across ("Basic 2" → "Basic 3"), matched the way an
 * upload matches classes, so capitals and spacing do not matter. An empty new
 * name keeps the old one.
 */
function classRenamer(groupMap: Record<string, string>) {
  const m = new Map<string, string>();
  for (const [from, to] of Object.entries(groupMap ?? {})) {
    const t = cleanText(to).slice(0, 60);
    if (t) m.set(groupKey(from), t);
  }
  return (g: string) => m.get(groupKey(g)) ?? g;
}

/**
 * The people of [fromId] (active ones, or only [only]) as upload rows, planned
 * against [targetId] by `planImport`. Row N of the plan is `picked[N - 1]`.
 */
async function planCopy(targetId: string, fromId: string, groupMap: Record<string, string>, only: Set<string> | null) {
  if (targetId === fromId) throw new AppError(400, 'Pick a different programme to copy from');
  const [{ data: target }, { data: source }] = await Promise.all([requireProgramme(targetId), requireProgramme(fromId)]);
  const rename = classRenamer(groupMap);
  const sourceAll = (await loadMembers(fromId))
    .filter((m) => m.data.status === 'ACTIVE')
    .sort((a, b) => a.data.group.localeCompare(b.data.group, undefined, { numeric: true }) || a.data.name.localeCompare(b.data.name));
  const picked = only ? sourceAll.filter((m) => only.has(m.id)) : sourceAll;
  const existing = await loadMembers(targetId);
  const rows: ImportRowInput[] = picked.map((m, i) => {
    const gs = m.data.guardians ?? [];
    const primary = gs.find((g) => g.primary) ?? gs[0];
    const second = gs.find((g) => g !== primary);
    return {
      row: i + 1,
      name: m.data.name,
      group: rename(m.data.group),
      externalId: m.data.externalId ?? undefined,
      guardianName: primary?.name || undefined,
      guardianPhone: primary?.phone,
      secondPhone: second?.phone,
    };
  });
  // A copied list has no file to fix, so a missing parent phone is not a reason
  // to leave a child behind: the go-live checklist still asks for one.
  const plan = planImport(sanitizeRows(rows), existing.map(toExisting), { requireGuardianPhone: false });
  return { fromId, target, source, sourceAll, picked, existing, plan };
}

function describeCopy(c: Awaited<ReturnType<typeof planCopy>>) {
  const byId = new Map(c.existing.map((m) => [m.id, m.data]));
  const rows = c.plan.rows.map((r) => {
    const src = c.picked[r.row - 1];
    const s = src.data as MemberDoc & Record<string, any>;
    const match = r.memberId ? byId.get(r.memberId) : null;
    return {
      sourceMemberId: src.id,
      name: r.values.name || s.name,
      group: r.values.group || s.group,
      fromGroup: s.group,
      externalId: s.externalId ?? null,
      guardianName: r.values.guardianName,
      guardianPhone: r.values.guardianPhone,
      hasPhoto: !!s.photo?.path,
      hasCode: !!s.checkInCode,
      // HERE: already on this programme. MAYBE: looks like someone here; a person decides.
      kind: r.kind === 'UNCHANGED' || r.kind === 'CHANGED' ? 'HERE' : r.kind === 'POSSIBLE_DUPLICATE' ? 'MAYBE' : r.kind,
      reasons: r.reasons,
      match: match ? { name: match.name, group: match.group } : null,
    };
  });
  const groups = new Map<string, number>();
  for (const m of c.sourceAll) groups.set(m.data.group, (groups.get(m.data.group) ?? 0) + 1);
  const counts = { NEW: 0, HERE: 0, MAYBE: 0, PROBLEM: 0 } as Record<string, number>;
  for (const r of rows) counts[r.kind] = (counts[r.kind] ?? 0) + 1;
  return {
    source: { id: c.fromId, name: c.source.name, institutionName: c.source.institutionName, status: c.source.status },
    groups: [...groups.entries()]
      .map(([group, count]) => ({ group, count }))
      .sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true })),
    rows,
    counts,
  };
}

export const mealProgrammeService = {
  // ── Institutions ──────────────────────────────────────────────────────────

  async listInstitutions() {
    const [instSnap, progSnap] = await Promise.all([institutions().get(), programmes().get()]);
    const progs = progSnap.docs.map((d) => programmeDto(d.id, d.data() as ProgrammeDoc));
    return instSnap.docs
      .map((d) => ({
        ...institutionDto(d.id, d.data() as InstitutionDoc),
        programmes: progs
          .filter((p) => p.institutionId === d.id)
          .sort((a, b) => a.name.localeCompare(b.name)),
      }))
      .sort((a, b) => a.name.localeCompare(b.name));
  },

  async saveInstitution(id: string | null, input: Partial<InstitutionDoc> & { name?: string; type?: InstitutionType }) {
    const name = cleanText(input.name);
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    for (const k of ['site', 'contactName', 'contactPhone', 'contactEmail', 'billingName', 'billingAddress'] as const) {
      if (input[k] !== undefined) patch[k] = cleanText(input[k]).slice(0, 200);
    }
    if (input.isActive !== undefined) patch.isActive = input.isActive === true;

    if (id === null) {
      if (!name) throw new AppError(400, 'Enter the name of the school or company');
      if (input.type !== 'SCHOOL' && input.type !== 'COMPANY') throw new AppError(400, 'Choose school or company');
      const dup = await institutions().where('nameLower', '==', name.toLowerCase()).limit(1).get();
      if (!dup.empty) throw new AppError(409, `"${name}" is already set up`);
      const ref = institutions().doc();
      await ref.set({
        site: '',
        contactName: '',
        contactPhone: '',
        contactEmail: '',
        billingName: '',
        billingAddress: '',
        isActive: true,
        ...patch,
        name,
        nameLower: name.toLowerCase(),
        type: input.type,
        createdAt: FieldValue.serverTimestamp(),
      });
      return institutionDto(ref.id, (await ref.get()).data() as InstitutionDoc);
    }

    const { ref, data } = await requireInstitution(id);
    if (input.name !== undefined) {
      if (!name) throw new AppError(400, 'Enter the name of the school or company');
      if (name.toLowerCase() !== data.nameLower) {
        const dup = await institutions().where('nameLower', '==', name.toLowerCase()).limit(1).get();
        if (!dup.empty) throw new AppError(409, `"${name}" is already set up`);
      }
      patch.name = name;
      patch.nameLower = name.toLowerCase();
    }
    await ref.set(patch, { merge: true });
    if (patch.name) {
      // The programme list shows the name without a second read; keep it true.
      const progs = await programmes().where('institutionId', '==', id).get();
      const batch = appDb().batch();
      progs.docs.forEach((d) => batch.set(d.ref, { institutionName: patch.name }, { merge: true }));
      await batch.commit();
    }
    return institutionDto(id, (await ref.get()).data() as InstitutionDoc);
  },

  // ── Programmes ────────────────────────────────────────────────────────────

  async createProgramme(institutionId: string, input: ProgrammeInput) {
    const { data: inst } = await requireInstitution(institutionId);
    const name = cleanText(input.name);
    if (!name) throw new AppError(400, 'Give the programme a name');
    const startDate = input.startDate ?? '';
    const endDate = input.endDate ?? null;
    validateDates(startDate, endDate);
    const school = inst.type === 'SCHOOL';
    const doc: ProgrammeDoc = {
      institutionId,
      institutionName: inst.name,
      institutionType: inst.type,
      name,
      status: 'DRAFT',
      startDate,
      endDate,
      weekdays: input.weekdays?.length ? input.weekdays : [1, 2, 3, 4, 5],
      slots: mergeSlots([], input.slots ?? [], startDate),
      // The two flows are two starting points, not two types: every rule below
      // can be changed on its own afterwards (finance review MP-003).
      countBasis: input.countBasis ?? (school ? 'CHECK_IN' : 'ORDER'),
      chargeTrigger: input.chargeTrigger ?? 'COLLECTED',
      payer: input.payer ?? (school ? 'GUARDIAN' : 'INSTITUTION'),
      allowAdvance: input.allowAdvance ?? school,
      allowArrears: input.allowArrears ?? true,
      billingInterval: input.billingInterval ?? (school ? 'TERM' : 'MONTH'),
      cutoffTime: input.cutoffTime ?? null,
      dormantAfterDays: input.dormantAfterDays ?? 30,
      goLive: null,
    };
    const ref = programmes().doc();
    await ref.set({ ...doc, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    if (input.dishes !== undefined || input.cutoffDaysBefore !== undefined || input.guaranteedMinimum !== undefined) {
      return this.updateProgramme(ref.id, {
        dishes: input.dishes,
        cutoffDaysBefore: input.cutoffDaysBefore,
        guaranteedMinimum: input.guaranteedMinimum,
      });
    }
    return this.getProgramme(ref.id);
  },

  async getProgramme(id: string) {
    const { data } = await requireProgramme(id);
    return { ...programmeDto(id, data), checklist: await buildChecklist(id, data) };
  },

  async updateProgramme(id: string, input: ProgrammeInput) {
    const { ref, data } = await requireProgramme(id);
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      const name = cleanText(input.name);
      if (!name) throw new AppError(400, 'Give the programme a name');
      patch.name = name;
    }
    const startDate = input.startDate ?? data.startDate;
    const endDate = input.endDate === undefined ? data.endDate : input.endDate;
    if (input.startDate !== undefined || input.endDate !== undefined) {
      validateDates(startDate, endDate ?? null);
      patch.startDate = startDate;
      patch.endDate = endDate ?? null;
    }
    if (input.weekdays !== undefined) {
      const days = [...new Set(input.weekdays)].filter((d) => Number.isInteger(d) && d >= 1 && d <= 7).sort();
      if (days.length === 0) throw new AppError(400, 'Choose at least one serving day');
      patch.weekdays = days;
    }
    if (input.slots !== undefined) {
      const today = new Date().toISOString().slice(0, 10);
      // A price changed on a live programme starts today, never in the past.
      patch.slots = mergeSlots(data.slots ?? [], input.slots, data.status === 'DRAFT' ? startDate : today);
    }
    for (const k of ['countBasis', 'chargeTrigger', 'payer', 'billingInterval', 'allowAdvance', 'allowArrears'] as const) {
      if (input[k] !== undefined) patch[k] = input[k];
    }
    if (input.cutoffTime !== undefined) {
      if (input.cutoffTime !== null && !/^([01]\d|2[0-3]):[0-5]\d$/.test(input.cutoffTime)) {
        throw new AppError(400, 'The cut-off time is not valid');
      }
      patch.cutoffTime = input.cutoffTime;
    }
    if (input.cutoffDaysBefore !== undefined) {
      if (!Number.isInteger(input.cutoffDaysBefore) || input.cutoffDaysBefore < 0 || input.cutoffDaysBefore > 14) {
        throw new AppError(400, 'The cut-off can be up to 14 days before the meal');
      }
      patch.cutoffDaysBefore = input.cutoffDaysBefore;
    }
    if (input.guaranteedMinimum !== undefined) {
      if (!Number.isInteger(input.guaranteedMinimum) || input.guaranteedMinimum < 0 || input.guaranteedMinimum > 100_000) {
        throw new AppError(400, 'The guaranteed minimum is not valid');
      }
      patch.guaranteedMinimum = input.guaranteedMinimum;
    }
    if (input.dishes !== undefined) {
      // A dish keeps its id for good: orders already placed point at it. One
      // taken off the menu is kept, switched off, so old orders still read.
      const current = data.dishes ?? [];
      const seen = new Set<string>();
      const next: NonNullable<ProgrammeDoc['dishes']> = [];
      for (const d of input.dishes) {
        const name = cleanText(d.name).slice(0, 80);
        if (!name || seen.has(name.toLowerCase())) continue;
        seen.add(name.toLowerCase());
        const known = current.find((c) => (d.id && c.id === d.id) || c.name.toLowerCase() === name.toLowerCase());
        next.push({ id: known?.id ?? programmes().doc().id.slice(0, 10), name, active: d.active !== false });
      }
      for (const c of current) if (!next.some((n) => n.id === c.id)) next.push({ ...c, active: false });
      if (next.length > 60) throw new AppError(400, 'A menu can hold up to 60 dishes');
      patch.dishes = next;
    }
    if (input.dormantAfterDays !== undefined) {
      if (!Number.isInteger(input.dormantAfterDays) || input.dormantAfterDays < 1 || input.dormantAfterDays > 365) {
        throw new AppError(400, 'Dormant period must be between 1 and 365 days');
      }
      patch.dormantAfterDays = input.dormantAfterDays;
    }
    await ref.set(patch, { merge: true });
    return this.getProgramme(id);
  },

  /** Go live: only when the checklist is complete, and it records who signed off. */
  async activate(id: string, actor: Actor) {
    const { ref, data } = await requireProgramme(id);
    if (data.status === 'ENDED') throw new AppError(409, 'This programme has ended');
    const checklist = await buildChecklist(id, data);
    if (!checklist.ready) {
      const first = checklist.items.find((i) => i.required && !i.done);
      throw new AppError(409, `Not ready to go live: ${first?.label ?? 'the checklist is incomplete'}`);
    }
    await ref.set(
      {
        status: 'ACTIVE',
        goLive: { signedOffAt: FieldValue.serverTimestamp(), signedOffBy: actor },
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return this.getProgramme(id);
  },

  async end(id: string) {
    const { ref } = await requireProgramme(id);
    await ref.set({ status: 'ENDED', updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return this.getProgramme(id);
  },

  // ── Duplicate a programme, and copy people from another one ───────────────

  /**
   * A new DRAFT programme made from another: its serving days, its meal slots at
   * today's price (starting on the new start date), its rules and its dish
   * menu, each only when asked for. People come across separately, through
   * `copyMembers`, and NO MONEY MOVES: credit and debts stay on the programme
   * where they arose. The copy needs its own go-live sign-off, so nothing is
   * served or charged on it until someone signs.
   */
  async duplicateProgramme(
    sourceId: string,
    input: {
      name: string;
      institutionId?: string;
      startDate: string;
      endDate?: string | null;
      copy?: { days?: boolean; meals?: boolean; rules?: boolean; dishes?: boolean };
    },
  ) {
    const { data: src } = await requireProgramme(sourceId);
    const copy = { days: true, meals: true, rules: true, dishes: true, ...(input.copy ?? {}) };
    validateDates(input.startDate ?? '', input.endDate ?? null);
    const today = new Date().toISOString().slice(0, 10);
    const slots = copy.meals
      ? (src.slots ?? []).map((s) => {
          // Today's price, or the latest one when none has started yet.
          const price = slotPriceOn(s, today) ?? slotPriceOn(s, '9999-12-31');
          return { name: s.name, ...(price !== null ? { priceCents: price, effectiveFrom: input.startDate } : {}) };
        })
      : [];
    const activeDishes = (src.dishes ?? []).filter((d) => d.active !== false);
    const created = await this.createProgramme(input.institutionId || src.institutionId, {
      name: input.name,
      startDate: input.startDate,
      endDate: input.endDate ?? null,
      ...(copy.days ? { weekdays: src.weekdays } : {}),
      slots,
      ...(copy.rules
        ? {
            countBasis: src.countBasis,
            chargeTrigger: src.chargeTrigger,
            payer: src.payer,
            allowAdvance: src.allowAdvance !== false,
            allowArrears: src.allowArrears !== false,
            billingInterval: src.billingInterval,
            cutoffTime: src.cutoffTime ?? null,
            cutoffDaysBefore: src.cutoffDaysBefore ?? 0,
            guaranteedMinimum: src.guaranteedMinimum ?? 0,
            dormantAfterDays: src.dormantAfterDays ?? 30,
          }
        : {}),
      ...(copy.dishes && activeDishes.length ? { dishes: activeDishes.map((d) => ({ name: d.name })) } : {}),
    });
    await programmes()
      .doc(created.id)
      .set({ copiedFrom: { programmeId: sourceId, name: src.name } }, { merge: true });
    return this.getProgramme(created.id);
  },

  /**
   * Who copying people from [fromProgrammeId] would bring, worked out by the
   * SAME matching an upload uses, so someone already here is never added twice.
   * Nothing is saved.
   */
  async previewCopy(targetId: string, input: { fromProgrammeId: string; groupMap?: Record<string, string> }) {
    return describeCopy(await planCopy(targetId, input.fromProgrammeId, input.groupMap ?? {}, null));
  },

  /**
   * Copy the ticked people. The plan is worked out again here, never trusted
   * from the preview. A new record keeps the person's parents, school number,
   * notes, QR code, card and photo, so what is already printed keeps working.
   * Their money does not move: it stays on the programme it was paid into.
   */
  async copyMembers(
    targetId: string,
    input: { fromProgrammeId: string; memberIds: string[]; groupMap?: Record<string, string>; confirmed?: string[] },
    actor: Actor,
    hooks: { copyPhoto?: (photo: { path: string; mimetype: string }, programmeId: string, memberId: string) => Promise<{ path: string; mimetype: string } | null> } = {},
  ) {
    const only = new Set(input.memberIds ?? []);
    if (only.size === 0) throw new AppError(400, 'Tick at least one person to copy');
    const c = await planCopy(targetId, input.fromProgrammeId, input.groupMap ?? {}, only);
    const confirmed = new Set(input.confirmed ?? []);
    const batcher = new Batcher();
    let created = 0;
    let alreadyHere = 0;
    let skipped = 0;
    let photos = 0;
    for (const r of c.plan.rows) {
      const src = c.picked[r.row - 1];
      if (!src) continue;
      if (r.kind === 'UNCHANGED' || r.kind === 'CHANGED') {
        alreadyHere++;
        continue;
      }
      if (r.kind === 'PROBLEM' || (r.kind === 'POSSIBLE_DUPLICATE' && !confirmed.has(src.id))) {
        skipped++;
        continue;
      }
      const s = src.data as MemberDoc & Record<string, any>;
      const gs = normaliseGuardians(
        (s.guardians ?? [])
          .filter((g) => !!normalizeGhanaPhoneToE164(g.phone ?? ''))
          .map((g) => ({ name: g.name, phone: g.phone, primary: g.primary === true })),
      );
      const ref = members().doc();
      let photo: { path: string; mimetype: string } | null = null;
      if (s.photo?.path && hooks.copyPhoto) {
        photo = await hooks.copyPhoto(s.photo, targetId, ref.id).catch(() => null);
        if (photo) photos++;
      }
      const personId = s.personId || src.id;
      const batch = await batcher.touch(2 + gs.length);
      batch.set(ref, {
        programmeId: targetId,
        institutionId: c.target.institutionId,
        name: r.values.name,
        nameLower: r.values.name.toLowerCase(),
        group: r.values.group,
        groupKey: groupKey(r.values.group),
        externalId: r.values.externalId,
        status: 'ACTIVE',
        statusHistory: [{ status: 'ACTIVE', at: Timestamp.now(), by: actor, reason: `Copied from ${c.source.name}` }],
        guardians: gs,
        guardianPhones: gs.map((g) => g.phone),
        notes: String(s.notes ?? '').slice(0, 500),
        personId,
        copiedFrom: { programmeId: input.fromProgrammeId, memberId: src.id },
        // What is already printed or handed out keeps working on the new programme.
        ...(s.checkInCode ? { checkInCode: s.checkInCode } : {}),
        ...(s.cardKey ? { cardKey: s.cardKey, cardNumber: s.cardNumber ?? s.cardKey } : {}),
        ...(photo ? { photo: { ...photo, at: Timestamp.now() } } : {}),
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      if (!s.personId) batch.set(members().doc(src.id), { personId }, { merge: true });
      queueGuardianLinks(batch, ref.id, [], gs);
      created++;
    }
    await batcher.flush();
    // In the upload history, so "where did these people come from?" has an answer.
    await imports().doc().set({
      programmeId: targetId,
      filename: `Copied from ${c.source.institutionName} · ${c.source.name}`,
      checksum: null,
      rowCount: c.plan.rows.length,
      counts: c.plan.counts,
      created,
      updated: 0,
      unchanged: alreadyHere,
      skipped,
      inactivated: 0,
      by: actor,
      at: FieldValue.serverTimestamp(),
    });
    return { created, alreadyHere, skipped, photos };
  },

  // ── Members ───────────────────────────────────────────────────────────────

  async listMembers(programmeId: string, input: { q?: string; group?: string; status?: MemberStatus } = {}) {
    await requireProgramme(programmeId);
    const all = await loadMembers(programmeId);
    const q = nameKey(input.q ?? '');
    const digits = (input.q ?? '').replace(/\D/g, '').replace(/^0/, '');
    const gk = input.group ? groupKey(input.group) : '';
    const rows = all
      .filter((m) => !input.status || m.data.status === input.status)
      .filter((m) => !gk || m.data.groupKey === gk)
      .filter(
        (m) =>
          !q ||
          nameKey(m.data.name).includes(q) ||
          (m.data.externalId ?? '').toLowerCase().includes(q) ||
          (digits.length >= 3 && (m.data.guardianPhones ?? []).some((p) => p.replace(/\D/g, '').includes(digits))),
      )
      .map((m) => memberDto(m.id, m.data))
      .sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.name.localeCompare(b.name));
    const groups = [...new Set(all.map((m) => m.data.group))].sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
    return {
      items: rows,
      groups,
      counts: {
        active: all.filter((m) => m.data.status === 'ACTIVE').length,
        inactive: all.filter((m) => m.data.status === 'INACTIVE').length,
      },
    };
  },

  /**
   * Add one member by hand. It runs the SAME check an upload does, so a child
   * typed in cannot be entered twice: a certain match is refused, a likely one
   * is refused until the caller says it really is someone else.
   */
  async addMember(
    programmeId: string,
    input: { name: string; group: string; externalId?: string; guardianName?: string; guardianPhone?: string; secondPhone?: string; notes?: string; confirmNotDuplicate?: boolean },
    actor: Actor,
  ) {
    const { data: programme } = await requireProgramme(programmeId);
    const existing = await loadMembers(programmeId);
    const plan = planImport(
      sanitizeRows([{ row: 1, ...input }]),
      existing.map(toExisting),
      { requireGuardianPhone: programme.payer === 'GUARDIAN' },
    );
    const row = plan.rows[0];
    if (row.kind === 'PROBLEM') throw new AppError(400, row.reasons[0]);
    if (row.kind === 'UNCHANGED' || row.kind === 'CHANGED') {
      const m = existing.find((e) => e.id === row.memberId)!;
      throw new AppError(409, `${m.data.name} is already on this programme, in ${m.data.group}`, true, 'MEMBER_EXISTS');
    }
    if (row.kind === 'POSSIBLE_DUPLICATE' && !input.confirmNotDuplicate) {
      throw new AppError(409, row.reasons[0] ?? 'This may be someone already on the list', true, 'MEMBER_POSSIBLE_DUPLICATE');
    }
    const batcher = new Batcher();
    const id = await this._create(batcher, programmeId, programme.institutionId, row.values, actor, cleanText(input.notes));
    await batcher.flush();
    return memberDto(id, (await members().doc(id).get()).data() as MemberDoc);
  },

  async _create(
    batcher: Batcher,
    programmeId: string,
    institutionId: string,
    v: { name: string; group: string; externalId: string | null; guardianName: string | null; guardianPhone: string | null; secondPhone: string | null },
    actor: Actor,
    notes = '',
  ) {
    const gs = normaliseGuardians(
      [
        v.guardianPhone ? { name: v.guardianName ?? '', phone: v.guardianPhone, primary: true } : null,
        v.secondPhone ? { name: '', phone: v.secondPhone } : null,
      ].filter(Boolean) as GuardianInput[],
    );
    const ref = members().doc();
    const batch = await batcher.touch(1 + gs.length);
    const doc: MemberDoc = {
      programmeId,
      institutionId,
      name: v.name,
      nameLower: v.name.toLowerCase(),
      group: v.group,
      groupKey: groupKey(v.group),
      externalId: v.externalId,
      status: 'ACTIVE',
      statusHistory: [{ status: 'ACTIVE', at: Timestamp.now(), by: actor, reason: 'Added' }],
      guardians: gs,
      guardianPhones: gs.map((g) => g.phone),
      notes: notes.slice(0, 500),
    };
    batch.set(ref, { ...doc, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    queueGuardianLinks(batch, ref.id, [], gs);
    return ref.id;
  },

  async updateMember(
    id: string,
    input: { name?: string; group?: string; externalId?: string | null; notes?: string; guardians?: GuardianInput[] },
  ) {
    const { ref, data } = await requireMember(id);
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      const name = cleanText(input.name);
      if (!name) throw new AppError(400, 'The name is missing');
      patch.name = name;
      patch.nameLower = name.toLowerCase();
    }
    if (input.group !== undefined) {
      const group = cleanText(input.group);
      if (!group) throw new AppError(400, 'The class or department is missing');
      patch.group = group;
      patch.groupKey = groupKey(group);
    }
    if (input.externalId !== undefined) {
      const ext = cleanText(input.externalId) || null;
      if (ext && ext.toLowerCase() !== (data.externalId ?? '').toLowerCase()) {
        const clash = (await loadMembers(data.programmeId)).find(
          (m) => m.id !== id && (m.data.externalId ?? '').toLowerCase() === ext.toLowerCase(),
        );
        if (clash) throw new AppError(409, `Number ${ext} already belongs to ${clash.data.name}`);
      }
      patch.externalId = ext;
    }
    if (input.notes !== undefined) patch.notes = cleanText(input.notes).slice(0, 500);
    const batch = appDb().batch();
    if (input.guardians !== undefined) {
      const gs = normaliseGuardians(input.guardians);
      patch.guardians = gs;
      patch.guardianPhones = gs.map((g) => g.phone);
      queueGuardianLinks(batch, id, data.guardians ?? [], gs);
    }
    batch.set(ref, patch, { merge: true });
    await batch.commit();
    return memberDto(id, (await ref.get()).data() as MemberDoc);
  },

  /** Leaving and coming back are status changes with a reason. Nothing is deleted. */
  async setMemberStatus(id: string, status: MemberStatus, reason: string, actor: Actor) {
    const { ref, data } = await requireMember(id);
    if (data.status === status) return memberDto(id, data);
    await ref.set(
      {
        status,
        statusHistory: FieldValue.arrayUnion({
          status,
          at: Timestamp.now(),
          by: actor,
          reason: cleanText(reason).slice(0, 200) || (status === 'INACTIVE' ? 'Marked inactive' : 'Marked active'),
        }),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return memberDto(id, (await ref.get()).data() as MemberDoc);
  },

  // ── List upload ───────────────────────────────────────────────────────────

  async previewImport(programmeId: string, rows: ImportRowInput[]) {
    const { data: programme } = await requireProgramme(programmeId);
    const existing = await loadMembers(programmeId);
    const plan = planImport(sanitizeRows(rows), existing.map(toExisting), {
      requireGuardianPhone: programme.payer === 'GUARDIAN',
    });
    return describePlan(plan, existing);
  },

  /**
   * Apply an upload. The plan is worked out AGAIN here from the rows and the
   * members as they are now, never trusted from the client: the list may have
   * changed since the preview, and a stale "new" must not become a duplicate.
   */
  async commitImport(
    programmeId: string,
    input: {
      rows: ImportRowInput[];
      decisions?: Record<string, RowDecision>;
      missing?: Record<string, MissingDecision>;
      filename?: string;
    },
    actor: Actor,
  ) {
    const { data: programme } = await requireProgramme(programmeId);
    const rows = sanitizeRows(input.rows);
    const existing = await loadMembers(programmeId);
    const byId = new Map(existing.map((m) => [m.id, m.data]));
    const plan = planImport(rows, existing.map(toExisting), {
      requireGuardianPhone: programme.payer === 'GUARDIAN',
    });
    const decisions: Record<number, RowDecision> = {};
    for (const [k, v] of Object.entries(input.decisions ?? {})) {
      // An UPDATE may only point at a member of THIS programme.
      if (v.action === 'UPDATE' && !byId.has(v.memberId)) continue;
      decisions[Number(k)] = v;
    }
    const actions = resolveImport(plan, decisions);
    const batcher = new Batcher();
    let created = 0;
    let updated = 0;

    for (const a of actions) {
      if (a.action === 'CREATE') {
        await this._create(batcher, programmeId, programme.institutionId, a.values, actor);
        created++;
      } else if (a.action === 'UPDATE' && a.memberId) {
        const cur = byId.get(a.memberId)!;
        const before = cur.guardians ?? [];
        // The file's phone joins the member's payers; it never silently removes
        // one that is already there.
        const merged = normaliseGuardians([
          ...(a.values.guardianPhone
            ? [{ name: a.values.guardianName ?? '', phone: a.values.guardianPhone, primary: true }]
            : []),
          ...before.map((g) => ({ name: g.name, phone: g.phone, primary: false })),
          ...(a.values.secondPhone ? [{ name: '', phone: a.values.secondPhone }] : []),
        ]).map((g) => ({ ...g, name: g.name || before.find((b) => b.phone === g.phone)?.name || '' }));
        const patch: Record<string, unknown> = {
          group: a.values.group,
          groupKey: groupKey(a.values.group),
          guardians: merged,
          guardianPhones: merged.map((g) => g.phone),
          updatedAt: FieldValue.serverTimestamp(),
        };
        if (nameKey(cur.name) !== nameKey(a.values.name)) {
          patch.name = a.values.name;
          patch.nameLower = a.values.name.toLowerCase();
        }
        if (a.values.externalId) patch.externalId = a.values.externalId;
        if (cur.status === 'INACTIVE') {
          patch.status = 'ACTIVE';
          patch.statusHistory = FieldValue.arrayUnion({
            status: 'ACTIVE',
            at: Timestamp.now(),
            by: actor,
            reason: 'Back on the uploaded list',
          });
        }
        const batch = await batcher.touch(1 + merged.length + before.length);
        batch.set(members().doc(a.memberId), patch, { merge: true });
        queueGuardianLinks(batch, a.memberId, before, merged);
        updated++;
      }
    }

    // Members the file left out: only the ones staff explicitly chose, and only
    // if the server also found them missing.
    let inactivated = 0;
    const reallyMissing = new Set(plan.missing.map((m) => m.memberId));
    for (const [memberId, choice] of Object.entries(input.missing ?? {})) {
      if (choice !== 'INACTIVATE' || !reallyMissing.has(memberId)) continue;
      const batch = await batcher.touch(1);
      batch.set(
        members().doc(memberId),
        {
          status: 'INACTIVE',
          statusHistory: FieldValue.arrayUnion({
            status: 'INACTIVE',
            at: Timestamp.now(),
            by: actor,
            reason: 'Not on the uploaded list',
          }),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      inactivated++;
    }
    await batcher.flush();

    const skipped = actions.filter((a) => a.action === 'NONE').length - plan.counts.UNCHANGED;
    const checksum = crypto.createHash('sha256').update(JSON.stringify(rows)).digest('hex');
    const record = {
      programmeId,
      filename: cleanText(input.filename).slice(0, 160) || null,
      checksum,
      rowCount: rows.length,
      counts: plan.counts,
      created,
      updated,
      unchanged: plan.counts.UNCHANGED,
      skipped,
      inactivated,
      by: actor,
      at: FieldValue.serverTimestamp(),
    };
    const ref = imports().doc();
    await ref.set(record);
    return { id: ref.id, created, updated, unchanged: plan.counts.UNCHANGED, skipped, inactivated };
  },

  async listImports(programmeId: string) {
    await requireProgramme(programmeId);
    const snap = await imports().where('programmeId', '==', programmeId).get();
    return snap.docs
      .map((d) => {
        const x = d.data() as any;
        return {
          id: d.id,
          filename: x.filename ?? null,
          rowCount: x.rowCount ?? 0,
          created: x.created ?? 0,
          updated: x.updated ?? 0,
          unchanged: x.unchanged ?? 0,
          skipped: x.skipped ?? 0,
          inactivated: x.inactivated ?? 0,
          by: x.by?.name ?? '',
          at: iso(x.at),
        };
      })
      .sort((a, b) => (b.at ?? '').localeCompare(a.at ?? ''));
  },

  // ── The Parents page ──────────────────────────────────────────────────────

  /**
   * Every parent with the children linked to their number, each child's
   * money, and the children on a parent-paid programme with no number at all.
   * Read-only. Three whole-collection reads, filtered by the app: fine for
   * the hundreds of members a store has; revisit before tens of thousands.
   */
  async parents() {
    const [pSnap, mSnap, bSnap, fSnap] = await Promise.all([
      programmes().get(),
      members().get(),
      root().collection('mp_balances').get(),
      // Only whether and when a face was enrolled: the templates stay unread.
      root().collection('mp_faces').select('count', 'enrolledAt').get(),
    ]);
    const faces = new Map(
      fSnap.docs.map((d) => {
        const f = d.data() as any;
        return [d.id, { enrolledAt: (f.enrolledAt?.toDate?.() as Date | undefined)?.toISOString() ?? null, captures: Number(f.count ?? 0) }];
      }),
    );
    const balances = new Map<string, ParentsBalanceIn>(
      bSnap.docs.map((d) => {
        const b = d.data() as any;
        return [
          d.id,
          {
            advanceCents: Number(b.advanceCents ?? 0),
            arrearsCents: Number(b.arrearsCents ?? 0),
            refundHeldCents: Number(b.refundHeldCents ?? 0),
            lastServedDate: (b.lastServedDate as string | null) ?? null,
          },
        ];
      }),
    );
    return buildParents({
      programmes: pSnap.docs.map((d) => {
        const p = d.data() as ProgrammeDoc;
        return {
          id: d.id,
          name: p.name,
          institutionName: p.institutionName ?? '',
          status: p.status,
          guardianPays: p.payer === 'GUARDIAN',
        };
      }),
      members: mSnap.docs.map((d) => {
        const m = d.data() as MemberDoc;
        return {
          id: d.id,
          programmeId: m.programmeId,
          name: m.name,
          group: m.group ?? '',
          externalId: m.externalId ?? null,
          status: m.status,
          notes: m.notes ?? '',
          guardians: (m.guardians ?? []).map((g) => ({ name: g.name ?? '', phone: g.phone, primary: g.primary === true })),
          // A face is kept under the person, so a copied record finds its owner's.
          face: faces.get(((m as any).personId as string) || d.id) ?? null,
        };
      }),
      balances,
    });
  },

  // ── Lookup by phone (the WhatsApp inbox's "who is this?") ─────────────────

  /** A guardian and their children, by phone. Null when the number is nobody's. */
  async guardianByPhone(phone: string | null) {
    const e164 = phone ? normalizeGhanaPhoneToE164(phone) : null;
    if (!e164) return null;
    const snap = await guardians().doc(guardianIdFor(e164)).get();
    if (!snap.exists) return null;
    const g = snap.data() as GuardianDoc;
    const ids = (g.memberIds ?? []).slice(0, 20);
    if (ids.length === 0) return null;
    const [docs, progSnap] = await Promise.all([
      appDb().getAll(...ids.map((id) => members().doc(id))),
      programmes().get(),
    ]);
    const progName = new Map(progSnap.docs.map((d) => [d.id, d.data() as ProgrammeDoc]));
    const wards = docs
      .filter((d) => d.exists)
      .map((d) => {
        const m = d.data() as MemberDoc;
        const p = progName.get(m.programmeId);
        return {
          memberId: d.id,
          name: m.name,
          group: m.group,
          status: m.status,
          programmeId: m.programmeId,
          programmeName: p?.name ?? '',
          institutionName: p?.institutionName ?? '',
        };
      })
      .sort((a, b) => a.name.localeCompare(b.name));
    if (wards.length === 0) return null;
    return { name: g.name ?? '', phone: g.phone, wards };
  },
};
