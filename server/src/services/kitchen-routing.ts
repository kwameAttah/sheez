import { getBranchId } from '../lib/tenant-context.js';
import { branchService } from './branch.service.js';
import { featureFlagService } from './feature-flag.service.js';

/**
 * Does an order taken at this branch go to the Kitchen Display?
 *
 * Two switches, both must be on: the store's `kitchen_orders` feature, and the
 * branch's own "Send orders to the kitchen display" (Settings → Branches →
 * edit; `kitchenDisplay` on the branch, absent = on). A pastry counter in a
 * store whose restaurant has a kitchen sells straight over the counter: its
 * sales are written exactly as a kitchen-off store writes them (`kitchenStatus:
 * SERVED`, no `kitchenSentAt`), so they never reach the board and nothing waits
 * on a ticket nobody will work.
 *
 * Every writer that decides `kitchenStatus` for a NEW order asks here. The
 * gate that refuses to close an unfinished ticket (lib/kitchen-gate.ts) still
 * reads the store flag alone: a skipped order is already SERVED and passes it.
 *
 * `branchId` is the ORDER's branch when the caller knows it (a webhook has no
 * active branch of its own); otherwise the request's.
 */
export async function kitchenEnabledAt(
  branchId: string | null | undefined,
  userId?: string | null,
): Promise<boolean> {
  const storeOn = await featureFlagService.isEnabled('kitchen_orders', { userId: userId ?? undefined });
  if (!storeOn) return false;
  return branchService.sendsToKitchen(branchId || getBranchId());
}
