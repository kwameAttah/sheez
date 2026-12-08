import { Router } from 'express';
import { authenticateSuperAdmin } from '../../middleware/superAuth.js';

import authRoutes from './auth.routes.js';
import tenantsRoutes from './tenants.routes.js';
import tenantUsersRoutes from './tenant-users.routes.js';
import plansRoutes from './plans.routes.js';
import subscriptionsRoutes from './subscriptions.routes.js';
import impersonationRoutes from './impersonation.routes.js';
import analyticsRoutes from './analytics.routes.js';
import configRoutes from './config.routes.js';
import auditRoutes from './audit.routes.js';
import usersRoutes from './users.routes.js';
import featuresRoutes from './features.routes.js';
import appReleaseRoutes from './app-release.routes.js';
import creditsRoutes from './credits.routes.js';
import leadsRoutes from './leads.routes.js';
import smsWalletRoutes from './sms-wallet.routes.js';
import devicesRoutes from './devices.routes.js';

const router = Router();

// Auth routes do NOT require authenticateSuperAdmin (login is public)
router.use('/auth', authRoutes);

// All other routes require super admin authentication
router.use('/tenants', authenticateSuperAdmin, tenantUsersRoutes);
router.use('/tenants', authenticateSuperAdmin, tenantsRoutes);
router.use('/plans', authenticateSuperAdmin, plansRoutes);
router.use('/subscriptions', authenticateSuperAdmin, subscriptionsRoutes);
router.use('/impersonation', authenticateSuperAdmin, impersonationRoutes);
router.use('/analytics', authenticateSuperAdmin, analyticsRoutes);
router.use('/config', authenticateSuperAdmin, configRoutes);
router.use('/audit', authenticateSuperAdmin, auditRoutes);
router.use('/users', authenticateSuperAdmin, usersRoutes);
router.use('/features', authenticateSuperAdmin, featuresRoutes);
router.use('/app-release', authenticateSuperAdmin, appReleaseRoutes);
router.use('/credits', authenticateSuperAdmin, creditsRoutes);
router.use('/leads', authenticateSuperAdmin, leadsRoutes);
router.use('/sms-wallet', authenticateSuperAdmin, smsWalletRoutes);
router.use('/devices', authenticateSuperAdmin, devicesRoutes);

export default router;
