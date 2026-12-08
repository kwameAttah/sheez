import { KitchenStatus } from '../constants/enums.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * Machine-readable code on the 409 below, so the POS can recognise this one
 * refusal and offer a confirm instead of showing it as a dead-end error.
 */
export const KITCHEN_NOT_READY = 'KITCHEN_NOT_READY';

/**
 * Refuse to close an online order the kitchen hasn't finished — unless the
 * cashier says to.
 *
 * Both ways of closing an online order from the register (settling it into a
 * sale, and "Mark collected" for a prepaid one) force `kitchenStatus: SERVED`.
 * That is right when the food has been handed over and wrong when it hasn't: it
 * wipes a live ticket off the kitchen board, and the order lands on DELIVERED
 * with `preparingAt`/`readyAt` still null — payment straight to delivered, the
 * kitchen never having accepted it. Nothing in the money path noticed, because
 * nothing was ever asked.
 *
 * So ask. This is a CONFIRM, not a ban: plenty of shops legitimately take the
 * money before (or without) the kitchen touching the ticket — counter service, a
 * kitchen working off paper, a drink poured at the till. `override` is the
 * cashier's explicit yes, and it is the caller's job to pass it only after a
 * human has said so; defaulting to refuse is what keeps an unattended caller
 * (or a future code path that forgets this exists) from closing silently.
 *
 * READY is finished as far as the kitchen is concerned — the food is waiting to
 * be handed over — so it passes, as does a shop with the kitchen display off.
 */
export function assertKitchenFinished(
  kitchenEnabled: boolean,
  kitchenStatus: KitchenStatus | string | null | undefined,
  override?: boolean
): void {
  if (!kitchenEnabled || override) return;
  if (kitchenStatus === KitchenStatus.NEW) {
    throw new AppError(
      409,
      "The kitchen hasn't started this order yet.",
      true,
      KITCHEN_NOT_READY
    );
  }
  if (kitchenStatus === KitchenStatus.PREPARING) {
    throw new AppError(
      409,
      'The kitchen is still preparing this order.',
      true,
      KITCHEN_NOT_READY
    );
  }
}
