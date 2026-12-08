/**
 * Channel-aware billing units.
 *
 * SMS is billed per GSM-7/UCS-2 SEGMENT ("parts"). WhatsApp (waapi) has no segment
 * concept — one message is one billable unit regardless of length. Both channels
 * share the same prepaid wallet, the same `sms_messages` row (`messageParts`), and
 * the same finalize/refund math (`messageParts × costPerMessage`); only the unit
 * count differs. Keeping that difference in ONE place means every send site stays a
 * one-liner and the ledger can never disagree with the debit.
 */
import { SmsProvider } from '../constants/enums.js';
import { calculateSmsParts } from './sms-parts.js';

export function isWhatsappProvider(provider: string | null | undefined): boolean {
  return provider === SmsProvider.WHATSAPP;
}

/**
 * Billable units for one message on the given provider. WhatsApp = 1 (or 0 for an
 * empty body, mirroring SMS); SMS = its segment count. This is the number written
 * to `messageParts` and multiplied by the resell price at every send site.
 */
export function billingUnits(provider: string | null | undefined, content: string): number {
  if (isWhatsappProvider(provider)) {
    return content && content.length > 0 ? 1 : 0;
  }
  return calculateSmsParts(content).parts;
}
