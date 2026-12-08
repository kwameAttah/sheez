import { normalizeGhanaPhoneToE164 } from './phone.js';

/**
 * Pure rules for bringing a school's or company's list into a meal programme
 * (docs/prd/meal-programmes-prd.md section 4; finance review MP-004 to MP-006).
 *
 * No Firestore and no clock: given the rows of a file and the members already
 * on the programme, `planImport` says what each row IS (new, unchanged,
 * changed, a possible duplicate, a problem) and which existing members the file
 * left out. The server shows that plan, takes the staff member's decisions and
 * applies them; the test (scripts/test-member-import.ts) drives this file alone.
 *
 * The three promises this file exists to keep:
 *   1. The same file uploaded twice changes nothing the second time.
 *   2. Two children are never merged on a guess. Anything short of certain is a
 *      POSSIBLE_DUPLICATE that a person decides.
 *   3. A child missing from the file is never removed by the import itself.
 */

export interface ImportRowInput {
  /** The row number in the file as the user sees it (header is row 1). */
  row: number;
  name: string;
  group: string;
  externalId?: string;
  guardianName?: string;
  guardianPhone?: string;
  secondPhone?: string;
}

export interface ExistingMember {
  id: string;
  name: string;
  group: string;
  externalId: string | null;
  status: 'ACTIVE' | 'INACTIVE';
  /** E.164 phones of the member's linked guardians. */
  guardianPhones: string[];
  guardianName: string | null;
}

export type RowKind = 'NEW' | 'UNCHANGED' | 'CHANGED' | 'POSSIBLE_DUPLICATE' | 'PROBLEM';
export type MatchedBy = 'EXTERNAL_ID' | 'NAME_AND_PHONE' | 'NAME_AND_GROUP';

export interface FieldChange {
  field: 'name' | 'group' | 'externalId' | 'guardianPhone' | 'guardianName' | 'status';
  from: string;
  to: string;
}

export interface PlannedRow {
  row: number;
  kind: RowKind;
  /** The cleaned values that would be saved. */
  values: {
    name: string;
    group: string;
    externalId: string | null;
    guardianName: string | null;
    guardianPhone: string | null;
    secondPhone: string | null;
  };
  /** The existing member this row is (or may be). */
  memberId: string | null;
  matchedBy: MatchedBy | null;
  changes: FieldChange[];
  /** Why a row is a PROBLEM or a POSSIBLE_DUPLICATE, in words for the screen. */
  reasons: string[];
  /** For a possible duplicate inside the file: the other row it resembles. */
  duplicateOfRow: number | null;
}

export interface ImportPlan {
  rows: PlannedRow[];
  /** Active members the file does not mention. Never changed without a decision. */
  missing: Array<{ memberId: string; name: string; group: string; externalId: string | null }>;
  counts: Record<RowKind, number> & { MISSING: number };
}

export interface ImportOptions {
  /** A school programme needs a guardian phone on every row; a company list does not. */
  requireGuardianPhone: boolean;
}

/** Collapse spacing and case so "  ama   OWUSU " and "Ama Owusu" are one name. */
export function nameKey(raw: string): string {
  return (raw ?? '')
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9 ]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

/** The same words in any order: "Owusu Ama" is "Ama Owusu" on another school's list. */
export function nameTokensKey(raw: string): string {
  return nameKey(raw).split(' ').filter(Boolean).sort().join(' ');
}

export function cleanText(raw: unknown): string {
  return String(raw ?? '').replace(/\s+/g, ' ').trim();
}

export function groupKey(raw: string): string {
  return cleanText(raw).toLowerCase().replace(/[^a-z0-9]+/g, '');
}

/** Edit distance, capped: only "one or two letters off" matters here. */
function editDistance(a: string, b: string, cap = 3): number {
  if (a === b) return 0;
  if (Math.abs(a.length - b.length) > cap) return cap + 1;
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    let best = i;
    for (let j = 1; j <= b.length; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
      best = Math.min(best, cur[j]);
    }
    if (best > cap) return cap + 1;
    prev = cur;
  }
  return prev[b.length];
}

/** Close enough to ask a person, never close enough to merge by itself. */
export function namesLookAlike(a: string, b: string): boolean {
  const ka = nameKey(a);
  const kb = nameKey(b);
  if (!ka || !kb) return false;
  if (ka === kb) return true;
  if (nameTokensKey(a) === nameTokensKey(b)) return true;
  const longer = Math.max(ka.length, kb.length);
  return longer >= 6 && editDistance(ka, kb, 2) <= 2;
}

/** Map a spreadsheet's own column headings onto ours. */
const HEADER_ALIASES: Record<keyof Omit<ImportRowInput, 'row'>, string[]> = {
  name: ['name', 'fullname', 'studentname', 'student', 'pupil', 'pupilname', 'childname', 'child', 'employee', 'employeename', 'staffname', 'membername', 'member'],
  group: ['class', 'group', 'grade', 'form', 'year', 'stage', 'department', 'dept', 'section', 'classroom'],
  externalId: ['id', 'studentid', 'studentnumber', 'studentno', 'admissionnumber', 'admissionno', 'indexnumber', 'staffid', 'staffnumber', 'staffno', 'employeeid', 'memberid', 'number', 'no'],
  guardianName: ['parent', 'parentname', 'guardian', 'guardianname', 'payer', 'payername', 'mother', 'father', 'parentguardian', 'parentsname', 'guardiansname'],
  guardianPhone: ['parentphone', 'guardianphone', 'phone', 'phonenumber', 'mobile', 'contact', 'whatsapp', 'whatsappnumber', 'parentcontact', 'parentnumber', 'guardiancontact', 'telephone', 'tel', 'parentsphone', 'parentsnumber', 'parentscontact', 'guardiansphone', 'guardiansnumber'],
  secondPhone: ['secondphone', 'phone2', 'otherphone', 'altphone', 'alternativephone', 'secondcontact', 'fatherphone', 'motherphone', 'employeephone'],
};

export function mapImportHeaders(raw: Record<string, unknown>): Omit<ImportRowInput, 'row'> {
  const out: Record<string, string> = {};
  for (const [heading, value] of Object.entries(raw)) {
    const key = heading.toLowerCase().replace(/[^a-z0-9]+/g, '');
    for (const [field, aliases] of Object.entries(HEADER_ALIASES)) {
      if (out[field] === undefined && aliases.includes(key)) {
        out[field] = cleanText(value);
        break;
      }
    }
  }
  return {
    name: out.name ?? '',
    group: out.group ?? '',
    externalId: out.externalId || undefined,
    guardianName: out.guardianName || undefined,
    guardianPhone: out.guardianPhone || undefined,
    secondPhone: out.secondPhone || undefined,
  };
}

function cleanPhone(raw: string | undefined): { value: string | null; bad: boolean } {
  const t = cleanText(raw);
  if (!t) return { value: null, bad: false };
  const e164 = normalizeGhanaPhoneToE164(t);
  return e164 ? { value: e164, bad: false } : { value: null, bad: true };
}

export function planImport(
  input: ImportRowInput[],
  existing: ExistingMember[],
  options: ImportOptions,
): ImportPlan {
  const byExternalId = new Map<string, ExistingMember>();
  const byName = new Map<string, ExistingMember[]>();
  for (const m of existing) {
    if (m.externalId) byExternalId.set(m.externalId.toLowerCase(), m);
    const k = nameKey(m.name);
    byName.set(k, [...(byName.get(k) ?? []), m]);
  }

  const claimed = new Set<string>(); // existing member ids a row has already matched
  const seenInFile: Array<{ row: number; nameKey: string; groupKey: string; externalId: string | null; phone: string | null; name: string }> = [];
  const rows: PlannedRow[] = [];

  for (const r of input) {
    const name = cleanText(r.name);
    const group = cleanText(r.group);
    const externalId = cleanText(r.externalId) || null;
    const guardianName = cleanText(r.guardianName) || null;
    const phone = cleanPhone(r.guardianPhone);
    const second = cleanPhone(r.secondPhone);
    const values = {
      name,
      group,
      externalId,
      guardianName,
      guardianPhone: phone.value,
      secondPhone: second.value,
    };
    const planned: PlannedRow = {
      row: r.row,
      kind: 'NEW',
      values,
      memberId: null,
      matchedBy: null,
      changes: [],
      reasons: [],
      duplicateOfRow: null,
    };

    // ── Problems: nothing else is decided about a row we cannot read ─────────
    if (!name) planned.reasons.push('The name is missing');
    if (!group) planned.reasons.push('The class or department is missing');
    if (phone.bad) planned.reasons.push(`"${cleanText(r.guardianPhone)}" is not a valid phone number`);
    if (second.bad) planned.reasons.push(`"${cleanText(r.secondPhone)}" is not a valid phone number`);
    if (options.requireGuardianPhone && !phone.value && !phone.bad) {
      planned.reasons.push('The parent or guardian phone is missing');
    }
    if (planned.reasons.length > 0) {
      planned.kind = 'PROBLEM';
      rows.push(planned);
      continue;
    }

    const nk = nameKey(name);
    const gk = groupKey(group);

    // ── The same person twice in this file ───────────────────────────────────
    const twin = seenInFile.find(
      (s) =>
        (externalId && s.externalId && s.externalId.toLowerCase() === externalId.toLowerCase()) ||
        (s.nameKey === nk && (s.groupKey === gk || (!!phone.value && s.phone === phone.value))),
    );
    if (twin) {
      planned.kind = 'POSSIBLE_DUPLICATE';
      planned.duplicateOfRow = twin.row;
      planned.reasons.push(`Looks the same as row ${twin.row} in this file`);
      rows.push(planned);
      continue;
    }
    seenInFile.push({ row: r.row, nameKey: nk, groupKey: gk, externalId, phone: phone.value, name });

    // ── Match to an existing member, most certain first (MP-005) ─────────────
    let match: ExistingMember | null = null;
    let matchedBy: MatchedBy | null = null;
    const sameName = (byName.get(nk) ?? []).filter((m) => !claimed.has(m.id));

    const idHit = externalId ? byExternalId.get(externalId.toLowerCase()) : undefined;
    if (idHit && !claimed.has(idHit.id)) {
      match = idHit;
      matchedBy = 'EXTERNAL_ID';
    } else {
      const byPhone = phone.value ? sameName.filter((m) => m.guardianPhones.includes(phone.value!)) : [];
      const byGroup = sameName.filter((m) => groupKey(m.group) === gk);
      if (byPhone.length === 1) {
        match = byPhone[0];
        matchedBy = 'NAME_AND_PHONE';
      } else if (byPhone.length === 0 && byGroup.length === 1) {
        match = byGroup[0];
        matchedBy = 'NAME_AND_GROUP';
      } else if (byPhone.length > 1 || byGroup.length > 1) {
        // Two existing children fit equally well. Never pick one.
        planned.kind = 'POSSIBLE_DUPLICATE';
        planned.memberId = (byPhone[0] ?? byGroup[0]).id;
        planned.reasons.push('More than one existing member has this name');
        rows.push(planned);
        continue;
      }
    }

    if (match) {
      // A school number that points at somebody with a different name is not a
      // match to apply silently: numbers get reused and mistyped.
      if (matchedBy === 'EXTERNAL_ID' && !namesLookAlike(match.name, name)) {
        planned.kind = 'POSSIBLE_DUPLICATE';
        planned.memberId = match.id;
        planned.matchedBy = matchedBy;
        planned.reasons.push(`Number ${externalId} belongs to ${match.name}, a different name`);
        rows.push(planned);
        continue;
      }
      claimed.add(match.id);
      planned.memberId = match.id;
      planned.matchedBy = matchedBy;
      const changes: FieldChange[] = [];
      // Capitals and spacing are not a change: "ama  OWUSU" must not overwrite a
      // well-typed "Ama Owusu" just because this term's sheet was typed in caps.
      if (nameKey(match.name) !== nk) changes.push({ field: 'name', from: match.name, to: name });
      if (groupKey(match.group) !== gk) changes.push({ field: 'group', from: match.group, to: group });
      if (externalId && (match.externalId ?? '').toLowerCase() !== externalId.toLowerCase()) {
        changes.push({ field: 'externalId', from: match.externalId ?? '', to: externalId });
      }
      if (phone.value && !match.guardianPhones.includes(phone.value)) {
        changes.push({ field: 'guardianPhone', from: match.guardianPhones[0] ?? '', to: phone.value });
      }
      if (guardianName && phone.value && match.guardianPhones.includes(phone.value) && (match.guardianName ?? '') !== guardianName && match.guardianPhones[0] === phone.value) {
        changes.push({ field: 'guardianName', from: match.guardianName ?? '', to: guardianName });
      }
      // On the list again after leaving: coming back is a change a person sees.
      if (match.status === 'INACTIVE') changes.push({ field: 'status', from: 'INACTIVE', to: 'ACTIVE' });
      planned.changes = changes;
      planned.kind = changes.length > 0 ? 'CHANGED' : 'UNCHANGED';
      rows.push(planned);
      continue;
    }

    // ── No certain match. Is there a near one a person should look at? ───────
    const near = existing.find(
      (m) =>
        !claimed.has(m.id) &&
        nameKey(m.name) !== nk &&
        namesLookAlike(m.name, name) &&
        (groupKey(m.group) === gk || (!!phone.value && m.guardianPhones.includes(phone.value))),
    );
    if (near) {
      planned.kind = 'POSSIBLE_DUPLICATE';
      planned.memberId = near.id;
      planned.reasons.push(`Looks like ${near.name} in ${near.group}`);
      rows.push(planned);
      continue;
    }
    // Same name, but neither the class nor the phone agrees: could be the same
    // child after moving class AND changing number, could be a namesake.
    if (sameName.length > 0) {
      planned.kind = 'POSSIBLE_DUPLICATE';
      planned.memberId = sameName[0].id;
      planned.reasons.push(`${sameName[0].name} is already in ${sameName[0].group}`);
      rows.push(planned);
      continue;
    }
    rows.push(planned);
  }

  // A possible duplicate still "speaks for" the member it points at: do not
  // also report that member as missing while the question is open.
  const spokenFor = new Set(claimed);
  for (const r of rows) if (r.kind === 'POSSIBLE_DUPLICATE' && r.memberId) spokenFor.add(r.memberId);

  const missing = existing
    .filter((m) => m.status === 'ACTIVE' && !spokenFor.has(m.id))
    .map((m) => ({ memberId: m.id, name: m.name, group: m.group, externalId: m.externalId }))
    .sort((a, b) => a.group.localeCompare(b.group) || a.name.localeCompare(b.name));

  const counts = { NEW: 0, UNCHANGED: 0, CHANGED: 0, POSSIBLE_DUPLICATE: 0, PROBLEM: 0, MISSING: missing.length };
  for (const r of rows) counts[r.kind]++;
  return { rows, missing, counts };
}

/** What staff decided about one row that needed a decision. */
export type RowDecision =
  | { action: 'SKIP' }
  | { action: 'ADD_NEW' }
  | { action: 'UPDATE'; memberId: string };

export type MissingDecision = 'KEEP' | 'INACTIVATE';

export interface ResolvedAction {
  row: number;
  action: 'CREATE' | 'UPDATE' | 'NONE';
  memberId: string | null;
  values: PlannedRow['values'];
}

/**
 * Turn a plan plus the staff member's decisions into what to write. Rows with
 * no decision take the SAFE default: new rows are created, certain matches are
 * updated, and anything uncertain or unreadable is left alone.
 */
export function resolveImport(
  plan: ImportPlan,
  decisions: Record<number, RowDecision>,
): ResolvedAction[] {
  const updating = new Set<string>();
  const out: ResolvedAction[] = [];
  for (const r of plan.rows) {
    const d = decisions[r.row];
    let action: ResolvedAction['action'] = 'NONE';
    let memberId: string | null = null;
    if (r.kind === 'PROBLEM') {
      action = 'NONE'; // a row that cannot be read is never written, whatever was sent
    } else if (d?.action === 'SKIP') {
      action = 'NONE';
    } else if (r.kind === 'NEW') {
      action = 'CREATE';
    } else if (r.kind === 'CHANGED') {
      action = 'UPDATE';
      memberId = r.memberId;
    } else if (r.kind === 'POSSIBLE_DUPLICATE') {
      if (d?.action === 'ADD_NEW') action = 'CREATE';
      else if (d?.action === 'UPDATE') {
        action = 'UPDATE';
        memberId = d.memberId;
      }
    }
    // Two rows can never be written onto the same member.
    if (action === 'UPDATE' && memberId) {
      if (updating.has(memberId)) action = 'NONE';
      else updating.add(memberId);
    }
    out.push({ row: r.row, action, memberId: action === 'UPDATE' ? memberId : null, values: r.values });
  }
  return out;
}
