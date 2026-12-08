import { randomBytes } from 'crypto';

/**
 * Temp passwords for accounts platform staff create on someone's behalf (store
 * owners from the console's Add-store flow, reprovisioned owners). base64url of
 * 9 random bytes = 12 chars / 72 bits of entropy; the fixed tail guarantees the
 * digit/symbol/upper classes without weakening the random part. Shown ONCE to
 * the operator and always paired with mustChangePassword: true.
 */
export function generateTempPassword(): string {
  return `${randomBytes(9).toString('base64url')}!2A`;
}
