import { normalizeGhanaPhoneToE164 } from './phone.js';

/**
 * Who a marketplace (WhatsApp) order is actually for.
 *
 * Asetena identifies a customer by a profile id, not a phone number — a
 * deliberate data-minimisation choice on their side. That is fine for filing an
 * order and useless for fulfilling one: a rider standing at the wrong gate needs
 * to ring somebody, and the shop cannot ring a profile id. Until now every
 * marketplace order was written with a sentinel `asetena:{profileId}` in the
 * phone field and the literal name "WhatsApp customer", which the POS then
 * offered a Call button for.
 *
 * Their spec has always had the fields (`customer.name` / `customer.phone`,
 * §8) — off per seller until someone turns them on. We now require them, so this
 * module is the single answer to "is this contact good enough to send a rider
 * on?", shared by the MCP's refusal and by the customer record it writes.
 */

/** The name every marketplace order carried before contact details were required. */
export const MARKETPLACE_PLACEHOLDER_NAME = 'WhatsApp customer';

/** How the un-callable stand-in phone was written. Not a number; never was. */
export const SENTINEL_PHONE_PREFIX = 'asetena:';

/** True for a stored phone that is the old stand-in rather than a real number. */
export function isSentinelPhone(phone: string | null | undefined): boolean {
  return String(phone ?? '').startsWith(SENTINEL_PHONE_PREFIX);
}

/**
 * Names that are technically present and answer nobody at a gate. WhatsApp
 * display handles are a rich source of these.
 */
const PLACEHOLDER_NAMES = new Set([
  MARKETPLACE_PLACEHOLDER_NAME.toLowerCase(),
  'customer',
  'guest',
  'unknown',
  'n/a',
  'na',
  'none',
  'null',
  'test',
]);

/**
 * The name a rider can ask for, or null.
 *
 * Requires at least one actual letter: a WhatsApp display name is frequently
 * "." or a string of emoji, and passing that through would satisfy a
 * length check while telling the shop nothing.
 */
export function usableCustomerName(raw: string | null | undefined): string | null {
  const name = String(raw ?? '').trim().replace(/\s+/g, ' ');
  if (name.length < 2) return null;
  if (PLACEHOLDER_NAMES.has(name.toLowerCase())) return null;
  if (!/\p{L}/u.test(name)) return null;
  return name.slice(0, 80);
}

/**
 * The number the shop can actually dial, in E.164, or null.
 *
 * Asetena sends bare digits (`"233201110001"`); `normalizeGhanaPhoneToE164`
 * already accepts that alongside `0…` and `+233…`, and returns null rather than
 * guessing at anything it cannot parse — which is exactly the answer we want,
 * because a number we cannot parse is a number nobody can ring.
 */
export function dialablePhone(raw: string | null | undefined): string | null {
  const value = String(raw ?? '').trim();
  if (!value || isSentinelPhone(value)) return null;
  return normalizeGhanaPhoneToE164(value);
}
