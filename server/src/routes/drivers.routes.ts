import { Router } from 'express';
import { z } from 'zod';
import { driverService } from '../services/driver.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const driverStatusEnum = z.enum(['AVAILABLE', 'ON_DELIVERY', 'OFFLINE']);

// GET /api/drivers
router.get(
  '/',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const { status, onShift } = req.query;
    const drivers = await driverService.list({
      status: status as any,
      onShift: onShift === 'true',
    });
    res.json({ success: true, data: drivers });
  })
);

// GET /api/drivers/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const driver = await driverService.getById(req.params.id);
    res.json({ success: true, data: driver });
  })
);

// GET /api/drivers/:id/orders
router.get(
  '/:id/orders',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const orders = await driverService.getActiveOrders(req.params.id);
    res.json({ success: true, data: orders });
  })
);

// GET /api/drivers/:id/stats
router.get(
  '/:id/stats',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;
    const stats = await driverService.getPerformanceStats(
      req.params.id,
      startDate as string,
      endDate as string
    );
    res.json({ success: true, data: stats });
  })
);

// POST /api/drivers/shift/start
router.post(
  '/shift/start',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const shift = await driverService.startShift(req.user!.id);
    res.status(201).json({ success: true, data: shift });
  })
);

// POST /api/drivers/shift/end
router.post(
  '/shift/end',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const shift = await driverService.endShift(req.user!.id);
    res.json({ success: true, data: shift });
  })
);

// PUT /api/drivers/status
router.put(
  '/status',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const { status } = driverStatusEnum.parse(req.body);
    const shift = await driverService.updateStatus(req.user!.id, status);
    res.json({ success: true, data: shift });
  })
);

// GET /api/drivers/me/orders
router.get(
  '/me/orders',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const orders = await driverService.getActiveOrders(req.user!.id);
    res.json({ success: true, data: orders });
  })
);

export default router;
