/**
 * Money helpers. Firestore has no decimal type, so every monetary value is
 * stored as integer cents. These helpers are the ONLY way money should cross
 * the boundary between client JSON (decimal) and Firestore documents (cents).
 *
 * Conversion uses string manipulation to avoid IEEE-754 rounding bugs
 * (e.g. 12.34 * 100 === 1233.9999999999998 in JavaScript).
 */

/**
 * Convert a decimal value (number, string, or Prisma Decimal-like) to integer cents.
 * Throws on invalid input rather than silently returning NaN.
 */
export function toCents(value: number | string | { toString(): string }): number {
  if (value === null || value === undefined) {
    throw new Error('toCents: value is null/undefined');
  }
  const str = typeof value === 'string' ? value.trim() : value.toString().trim();
  if (str.length === 0) throw new Error('toCents: empty string');

  const negative = str.startsWith('-');
  const body = negative ? str.slice(1) : str;
  if (!/^\d+(\.\d+)?$/.test(body)) {
    throw new Error(`toCents: invalid numeric string "${str}"`);
  }
  const [whole, frac = ''] = body.split('.');
  const padded = (frac + '00').slice(0, 2);
  const cents = Number(whole) * 100 + Number(padded);
  return negative ? -cents : cents;
}

/**
 * Convert integer cents back to a JS number with two-decimal precision (for
 * client JSON responses). Note: this is NOT safe to use in further
 * arithmetic — only at the response boundary.
 */
export function fromCents(cents: number): number {
  if (!Number.isInteger(cents)) {
    throw new Error(`fromCents: value must be an integer, got ${cents}`);
  }
  return cents / 100;
}

/**
 * Sum a list of integer cent values. Defined for symmetry — JS handles integer
 * sums fine up to 2^53, which is ~$90 trillion in cents.
 */
export function sumCents(values: number[]): number {
  let total = 0;
  for (const v of values) {
    if (!Number.isInteger(v)) throw new Error(`sumCents: non-integer value ${v}`);
    total += v;
  }
  return total;
}
