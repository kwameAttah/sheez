/**
 * Ghana phone-number helpers (E.164, +233).
 *
 * Consolidates the previously-duplicated normalizers (public.routes.ts,
 * sms-receipt.service.ts) and gives the SMS path a single canonical key so that:
 *   - campaign recipients are de-duplicated by one canonical number (a contact
 *     stored as "0249..." and "+233249..." is charged & texted exactly once);
 *   - inbound STOP replies match a customer regardless of stored format;
 *   - duplicate customer records aren't created across number formats.
 *
 * `phoneNormalized` on the customer doc stays strip-only (for loose prefix
 * search); these helpers normalize on demand at the SMS/identity boundaries.
 *
 * Ghana national numbers are 9 significant digits after the "0" trunk prefix,
 * e.g. 024 123 4567 -> national 241234567 -> E.164 +233241234567.
 */

const GH_CC = '233';

/** Keep digits and a single leading '+'. */
function clean(raw: string): string {
  const trimmed = (raw ?? '').trim();
  const hasPlus = trimmed.startsWith('+');
  return (hasPlus ? '+' : '') + trimmed.replace(/[^\d]/g, '');
}

/**
 * Normalize a Ghana phone number to E.164 (+233XXXXXXXXX), or null if it can't
 * be confidently parsed as one. Never throws — callers log/skip on null.
 */
export function normalizeGhanaPhoneToE164(raw: string): string | null {
  if (!raw) return null;
  let s = clean(raw);
  if (s.startsWith('+')) s = s.slice(1);

  // 233XXXXXXXXX (country code + 9)
  if (s.startsWith(GH_CC) && s.length === GH_CC.length + 9) return `+${s}`;
  // 0XXXXXXXXX (trunk prefix + 9)
  if (s.startsWith('0') && s.length === 10) return `+${GH_CC}${s.slice(1)}`;
  // bare national XXXXXXXXX (lost its leading 0)
  if (s.length === 9 && !s.startsWith('0')) return `+${GH_CC}${s}`;
  return null;
}

/**
 * Distinct plausible *stored* representations of a Ghana number, for looking a
 * customer up across historical formats (phoneNormalized is strip-only, so
 * older docs may hold any of these). Always includes the cleaned input. Capped
 * well under Firestore's 30-value `in` limit.
 */
export function ghanaPhoneCandidates(raw: string): string[] {
  const out = new Set<string>();
  const cleaned = clean(raw);
  if (cleaned) out.add(cleaned);
  const stripPlus = cleaned.replace(/^\+/, '');
  if (stripPlus) out.add(stripPlus);

  const e164 = normalizeGhanaPhoneToE164(raw);
  if (e164) {
    const national = e164.slice(`+${GH_CC}`.length); // 9 digits
    out.add(e164); // +233XXXXXXXXX
    out.add(`${GH_CC}${national}`); // 233XXXXXXXXX
    out.add(`0${national}`); // 0XXXXXXXXX
    out.add(national); // XXXXXXXXX
  }
  return Array.from(out).filter(Boolean);
}

/**
 * Prefix-equivalent forms of a possibly-PARTIAL Ghana number, for prefix search
 * over the strip-only `phoneNormalized` field. Unlike [ghanaPhoneCandidates]
 * (which needs a complete, parseable number), this slices the trunk `0` / `233`
 * country-code prefixes without requiring full length, so searching `055361`
 * also matches a doc stored as `+233553617445`. Returns `[]` when the term has
 * no digits (a name/email search) so phone query legs can be skipped entirely.
 */
export function ghanaPhonePrefixCandidates(raw: string): string[] {
  const cleaned = clean(raw);
  const bare = cleaned.replace(/^\+/, '');
  if (!bare) return [];

  const out = new Set<string>([cleaned, bare]);
  if (bare.startsWith('0')) {
    // Local trunk form: 0XXXX… → +233XXXX… / 233XXXX… / XXXX…
    const national = bare.slice(1);
    out.add(`+${GH_CC}${national}`);
    out.add(`${GH_CC}${national}`);
    if (national) out.add(national);
  } else if (bare.startsWith(GH_CC)) {
    // Country-code form: 233XXXX… → +233XXXX… / 0XXXX… / XXXX…
    const national = bare.slice(GH_CC.length);
    out.add(`+${bare}`);
    out.add(`0${national}`);
    if (national) out.add(national);
  } else {
    // Bare national fragment: XXXX… → 0XXXX… / +233XXXX… / 233XXXX…
    out.add(`0${bare}`);
    out.add(`+${GH_CC}${bare}`);
    out.add(`${GH_CC}${bare}`);
  }
  return Array.from(out).filter(Boolean);
}

/**
 * Wire format for Hubtel's SMSC: the international number WITHOUT '+', e.g.
 * 233241234567. Falls back to digit-stripped input if it isn't a parseable
 * Ghana number (don't drop the send — let the gateway decide).
 */
export function toHubtelMsisdn(raw: string): string {
  const e164 = normalizeGhanaPhoneToE164(raw);
  if (e164) return e164.replace(/^\+/, '');
  return clean(raw).replace(/^\+/, '');
}

/**
 * Wire format for BMS / mNotify: the LOCAL trunk form, e.g. 0241234567 (their
 * API examples use `["0241234567", ...]`). Falls back to digit-stripped input
 * if it isn't a parseable Ghana number (don't drop the send — let the gateway
 * decide).
 */
export function toLocalGhanaMsisdn(raw: string): string {
  const e164 = normalizeGhanaPhoneToE164(raw);
  if (e164) return `0${e164.slice(`+${GH_CC}`.length)}`; // +233XXXXXXXXX -> 0XXXXXXXXX
  return clean(raw).replace(/^\+/, '');
}

/**
 * Wire format for WhatsApp / waapi.app: the international MSISDN (no '+') with the
 * `@c.us` chat suffix, e.g. 233241234567@c.us. Reuses [toHubtelMsisdn] for the
 * digits and falls back to digit-stripped input if the number isn't a parseable
 * Ghana number (don't drop the send — let waapi decide).
 */
export function toWaapiChatId(raw: string): string {
  return `${toHubtelMsisdn(raw)}@c.us`;
}
