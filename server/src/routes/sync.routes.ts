import { Router } from 'express';
import { syncService } from '../services/sync.service.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { AppError } from '../middleware/errorHandler.js';

const router = Router();

// GET /api/sync/initial — full dataset for offline bootstrap
router.get(
  '/initial',
  requirePermission('pos.access'),
  asyncHandler(async (_req, res) => {
    const data = await syncService.getInitialSyncData();
    res.json({ success: true, data });
  }),
);

// GET /api/sync/changes?since=<ISO8601> — delta changes since timestamp
router.get(
  '/changes',
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const sinceParam = req.query.since as string;
    if (!sinceParam) {
      throw new AppError(400, 'Missing required query parameter: since');
    }

    const since = new Date(sinceParam);
    if (isNaN(since.getTime())) {
      throw new AppError(400, 'Invalid date format for "since" parameter');
    }

    const data = await syncService.getDeltaChanges(since);
    res.json({ success: true, data });
  }),
);

// POST /api/sync/push — push a single offline mutation
router.post(
  '/push',
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const result = await syncService.processPushMutation(req.body, req.user!.id);
    res.json({ success: true, data: result });
  }),
);

export default router;
