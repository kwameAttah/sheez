import { Router } from 'express';
import { z } from 'zod';
import { appReleaseService } from '../../services/super-admin/app-release.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const platformSchema = z.enum(['web', 'android', 'ios']);
const versionSchema = z.string().regex(/^\d+\.\d+\.\d+$/, 'Version must be in x.y.z form');

// GET /super-admin/app-release/:platform - current "latest release" config
router.get(
  '/:platform',
  asyncHandler(async (req, res) => {
    const platform = platformSchema.parse(req.params.platform);
    const release = await appReleaseService.getRelease(platform);
    res.json({ success: true, data: release });
  })
);

// PUT /super-admin/app-release/:platform - set the "latest release" config
router.put(
  '/:platform',
  asyncHandler(async (req, res) => {
    const platform = platformSchema.parse(req.params.platform);
    const schema = z.object({
      latestVersion: versionSchema.optional(),
      releaseNotes: z.string().max(2000).optional(),
      mandatory: z.boolean().optional(),
      minSupportedVersion: versionSchema.optional(),
      // Direct installer URL (e.g. the Android POS APK for the customer display).
      // Allows '' to clear it. Surfaced to tenants via GET /api/app/customer-display.
      downloadUrl: z.string().max(1000).optional(),
    });
    const input = schema.parse(req.body);
    const release = await appReleaseService.setRelease(platform, input, req.superAdmin!.id);
    res.json({ success: true, data: release });
  })
);

export default router;
