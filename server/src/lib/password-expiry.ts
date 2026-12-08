import type { Timestamp } from 'firebase-admin/firestore';

const DAY_MS = 24 * 60 * 60 * 1000;

/**
 * Whether a user's password has aged past the tenant's expiry policy.
 *
 * The baseline is `passwordChangedAt` (stamped whenever a password is set), and
 * falls back to `createdAt` for users who predate the field. When neither is
 * present the check fails OPEN (returns false) so a legacy doc with no usable
 * timestamp is never locked out. `expiryDays <= 0` disables expiry entirely.
 */
export function isPasswordExpired(
  meta: { passwordChangedAt?: Timestamp | null; createdAt?: Timestamp | null },
  expiryDays: number,
  nowMs: number
): boolean {
  if (!expiryDays || expiryDays <= 0) return false;
  const baseline = meta.passwordChangedAt ?? meta.createdAt ?? null;
  if (!baseline) return false;
  const baselineMs = baseline.toMillis();
  return nowMs - baselineMs > expiryDays * DAY_MS;
}
