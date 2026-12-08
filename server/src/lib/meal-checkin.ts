/**
 * Meal check-in methods: the rules with no clock and no database.
 *
 *   LIST      tap the name on the serving list (always available as the fallback)
 *   PHOTO     the list with each person's photo, confirmed before serving
 *   QR        scan the person's printed QR code
 *   CARD      tap or swipe a card whose number is on the person's record
 *   TERMINAL  a fingerprint or face terminal recognises the person and tells us who
 *   BIO_SCANNER  the Foodbase scanner app on a phone recognises the person's face
 *
 * The store picks ONE as its way of checking in. Whatever it picks, the name
 * list stays reachable: a lost card or an unrecognised finger must never mean a
 * child goes without lunch.
 */

export const CHECK_IN_METHODS = ['LIST', 'PHOTO', 'QR', 'CARD', 'TERMINAL', 'BIO_SCANNER'] as const;
export type CheckInMethod = (typeof CHECK_IN_METHODS)[number];

export const resolveMethod = (v: unknown): CheckInMethod =>
  (CHECK_IN_METHODS as readonly string[]).includes(String(v)) ? (v as CheckInMethod) : 'LIST';

/**
 * What a scanner or a card reader hands us, made comparable: capitals, and only
 * letters and digits. A reader may add spaces, a dash or a line ending, and a
 * QR code may be wrapped in a link.
 */
export function codeKey(raw: unknown): string {
  let s = String(raw ?? '').trim();
  // A QR that carries a link: the code is its last part.
  const slash = s.lastIndexOf('/');
  if (/^https?:\/\//i.test(s) && slash >= 0) s = s.slice(slash + 1);
  return s.toUpperCase().replace(/[^A-Z0-9]/g, '');
}

/** A card number worth storing: long enough not to collide by accident. */
export const validCardKey = (key: string) => key.length >= 4 && key.length <= 40;

/** Printed QR codes start with this, so a scan of something else is told apart. */
export const QR_PREFIX = 'FBM';
const ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; // no 0/O, 1/I/L

export function mintCheckInCode(randomBytes: Uint8Array): string {
  let out = QR_PREFIX;
  for (const b of randomBytes) out += ALPHABET[b % ALPHABET.length];
  return out;
}

/**
 * Prepaid meal cards: 16 digits like a bank card, so they look and read like
 * one. They start with 9 (ISO/IEC 7812 "national use"), never a payment
 * network's first digit, so no card machine takes one for a bank card, and the
 * last digit is a Luhn check digit, so a number typed with one digit wrong is
 * caught.
 */
export const CARD_PREFIX = '9';
export const CARD_LENGTH = 16;

/** The Luhn check digit for [body] (digits only). */
export function luhnCheckDigit(body: string): string {
  let sum = 0;
  for (let i = 0; i < body.length; i++) {
    // From the right, every second digit of the body (the one next to the check digit first) is doubled.
    let d = Number(body[body.length - 1 - i]);
    if (i % 2 === 0) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
  }
  return String((10 - (sum % 10)) % 10);
}

export const luhnValid = (num: string) =>
  /^\d{2,}$/.test(num) && luhnCheckDigit(num.slice(0, -1)) === num.slice(-1);

/** A new card number from [randomBytes] (at least 14). Digits only. */
export function mintCardNumber(randomBytes: Uint8Array): string {
  let body = CARD_PREFIX;
  for (let i = 0; body.length < CARD_LENGTH - 1; i++) body += String(randomBytes[i % randomBytes.length] % 10);
  return body + luhnCheckDigit(body);
}

/** "9012345678901234" → "9012 3456 7890 1234". */
export const formatCardNumber = (digits: string) => digits.replace(/(\d{4})(?=\d)/g, '$1 ');

export interface CodeHolder {
  memberId: string;
  codes: string[];
}

/** Who a scanned code belongs to, among the people on a list. Null when nobody. */
export function findByCode<T extends CodeHolder>(rows: T[], raw: unknown): T | null {
  const key = codeKey(raw);
  if (!key) return null;
  return rows.find((r) => r.codes.includes(key)) ?? null;
}

/**
 * Face templates from the scanner app (the BIO_SCANNER method). A template is
 * the list of numbers the app's face model gives for one capture; the app
 * compares them on the phone. One to three captures per person.
 */
export const FACE_TEMPLATE_LENGTH = 192;
export const FACE_MAX_TEMPLATES = 3;

/** The templates as sent, or null when they are not what the scanner app makes. */
export function cleanFaceTemplates(raw: unknown): number[][] | null {
  if (!Array.isArray(raw) || raw.length < 1 || raw.length > FACE_MAX_TEMPLATES) return null;
  const out: number[][] = [];
  for (const t of raw) {
    if (!Array.isArray(t) || t.length !== FACE_TEMPLATE_LENGTH) return null;
    // A normalised template has every value within [-1, 1]; allow a little slack.
    if (!t.every((x) => typeof x === 'number' && Number.isFinite(x) && Math.abs(x) <= 2)) return null;
    out.push(t.map((x) => Math.round(x * 1e6) / 1e6));
  }
  return out;
}
