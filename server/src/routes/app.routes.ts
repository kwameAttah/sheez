import { Router } from 'express';
import { appReleaseService, semverGt } from '../services/super-admin/app-release.service.js';
import { featureFlagService } from '../services/feature-flag.service.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// Tenant gating the in-app "Update now" prompt: a tenant is offered the latest
// release only when its `system_update_channel` feature flag is ON. The flag is
// toggled per tenant from the super-admin portal (hirobase-admin).
const UPDATE_CHANNEL_FLAG = 'system_update_channel';

// GET /api/app/update-status?platform=web&version=x.y.z
//
// Tenant-scoped (mounted after authenticate + resolveTenant). Tells the app
// whether THIS tenant should show the "Update now" button for its running
// version, and whether the update is mandatory.
router.get(
  '/update-status',
  asyncHandler(async (req, res) => {
    const platform = typeof req.query.platform === 'string' ? req.query.platform : 'web';
    const version = typeof req.query.version === 'string' ? req.query.version : '0.0.0';

    const [release, flags] = await Promise.all([
      appReleaseService.getRelease(platform),
      featureFlagService.resolveFlags({}),
    ]);

    const onChannel = flags[UPDATE_CHANNEL_FLAG] === true;
    const newer = semverGt(release.latestVersion, version);
    const updateAvailable = onChannel && newer;
    const mandatory =
      updateAvailable &&
      (release.mandatory || semverGt(release.minSupportedVersion ?? '0.0.0', version));

    // Never let a stale "no update" answer get cached by the browser/CDN.
    res.set('Cache-Control', 'no-store');
    res.json({
      success: true,
      data: {
        updateAvailable,
        latestVersion: release.latestVersion,
        mandatory,
        releaseNotes: release.releaseNotes ?? '',
      },
    });
  })
);

// GET /api/app/customer-display
//
// Returns the installable Android POS build that drives the customer-facing
// secondary display (dual-screen terminals). The download URL is published from
// the super-admin portal into platform_app_releases/android; until then
// `available` is false and the app shows a "coming soon" state.
router.get(
  '/customer-display',
  asyncHandler(async (_req, res) => {
    const release = await appReleaseService.getRelease('android');
    const downloadUrl = release.downloadUrl ?? '';

    res.set('Cache-Control', 'no-store');
    res.json({
      success: true,
      data: {
        available: downloadUrl.length > 0,
        downloadUrl,
        version: release.latestVersion,
        releaseNotes: release.releaseNotes ?? '',
      },
    });
  })
);

export default router;
