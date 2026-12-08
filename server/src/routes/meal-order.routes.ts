import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { mealCompanyService } from '../services/meal-company.service.js';

/**
 * The employee's own meal-ordering page (`/meal-order/{token}`). No auth: the
 * unguessable token is the whole gate, as for `/renew/{token}` and
 * `/apply/{token}`. It is safe because of what the link CAN do: read one
 * employee's own name and choices, and set that employee's own choice before
 * the cut-off. It shows no colleague, no price and no balance.
 *
 * Mounted outside the tenant chain: the store is resolved from the token.
 */

const router = Router();
const token = z.string().min(8).max(64).regex(/^[A-Za-z0-9_-]+$/);
const id = z.string().min(1).max(60).regex(/^[A-Za-z0-9_-]+$/);

router.get(
  '/:token',
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCompanyService.openLink(token.parse(req.params.token)) });
  }),
);

router.post(
  '/:token',
  asyncHandler(async (req, res) => {
    const body = z
      .object({ date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/), slotId: id, dishId: id.nullable() })
      .parse(req.body);
    res.json({ success: true, data: await mealCompanyService.chooseByLink(token.parse(req.params.token), body as any) });
  }),
);

/**
 * A fingerprint or face terminal reporting who it recognised
 * (`POST /api/meal-terminal/{key}`, body `{ userId, slotId?, eventId? }`).
 * The key is the whole gate and is in the path because many terminals can be
 * given a URL and nothing else. No fingerprint or face data is accepted here:
 * only the number the terminal knows the person by.
 */
export const mealTerminalRouter = Router();
mealTerminalRouter.post(
  '/:key',
  asyncHandler(async (req, res) => {
    const key = z.string().min(20).max(120).regex(/^[A-Za-z0-9_-]+$/).parse(req.params.key);
    const body = z
      .object({
        userId: z.union([z.string(), z.number()]).transform((v) => String(v)),
        slotId: id.optional(),
        eventId: z.union([z.string(), z.number()]).transform((v) => String(v)).optional(),
      })
      .parse(req.body ?? {});
    const { mealCheckInService } = await import('../services/meal-checkin.service.js');
    res.json({ success: true, data: await mealCheckInService.terminalCheckIn(key, body as any) });
  }),
);

export default router;
