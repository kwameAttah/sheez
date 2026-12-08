import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { requireRole } from '../middleware/roleGuard.js';
import { requireStaffGrant } from '../middleware/staffGrants.js';
import { UserRole } from '../constants/enums.js';
import { domainService } from '../services/domain.service.js';
import { getTenantId, getTenantRoot } from '../lib/tenant-context.js';

/**
 * Tenant-facing custom-domain surface (white-label).
 *
 * Ownership split, mirroring payment-settings/payouts:
 *   - Any admin (`settings.view`) may READ the current domain + its status, so a
 *     shop owner can see the DNS records they need to set and whether it's live.
 *   - Only PLATFORM STAFF (SYSTEM_ADMIN) may attach / verify / remove a domain —
 *     it requires Firebase Hosting + Auth console steps a tenant can't do, and is
 *     a paid add-on. `requirePermission('settings.edit')` alone is not enough
 *     because hasPermission() passes unconditionally for a tenant-side ADMIN, so
 *     the writes are role-gated too (same reasoning as payment-settings/keys).
 *
 * The separate super-admin endpoints (POST /super-admin/tenants/:id/custom-domain*)
 * remain for the external hirobase-admin portal; both call the same domainService.
 */

const router = Router();

const attachSchema = z.object({
  host: z.string().min(3).max(253),
  note: z.string().max(500).nullable().optional(),
});

function isoOrNull(value: unknown): string | null {
  const d = (value as { toDate?: () => Date })?.toDate?.();
  return d ? d.toISOString() : null;
}

function mapCustomDomain(cd: Record<string, unknown> | undefined | null) {
  if (!cd || !cd.host) return null;
  return {
    host: String(cd.host),
    status: String(cd.status ?? 'none'),
    kind: String(cd.kind ?? 'full'),
    provider: String(cd.provider ?? 'firebase-hosting'),
    note: (cd.note as string | undefined) ?? null,
    requestedAt: isoOrNull(cd.requestedAt),
    verifiedAt: isoOrNull(cd.verifiedAt),
  };
}

// GET /api/custom-domain — current state (null when none). Read-only for admins.
router.get(
  '/',
  requirePermission('settings.view'),
  asyncHandler(async (_req, res) => {
    const snap = await getTenantRoot().get();
    const cd = snap.exists ? (snap.data() as Record<string, unknown>).customDomain : null;
    res.json({ success: true, data: mapCustomDomain(cd as Record<string, unknown> | null) });
  }),
);

// POST /api/custom-domain — register a host (status → pending). SYSTEM_ADMIN only.
router.post(
  '/',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('custom_domain'),
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const { host, note } = attachSchema.parse(req.body);
    await domainService.attachDomain(getTenantId(), host, { note }, req.user!.id);
    res.status(201).json({ success: true });
  }),
);

// POST /api/custom-domain/verify — flip pending → active. SYSTEM_ADMIN only.
router.post(
  '/verify',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('custom_domain'),
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    await domainService.verifyDomain(getTenantId(), req.user!.id);
    res.json({ success: true });
  }),
);

// POST /api/custom-domain/remove — detach (status → disabled). SYSTEM_ADMIN only.
router.post(
  '/remove',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('custom_domain'),
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    await domainService.removeDomain(getTenantId(), req.user!.id);
    res.json({ success: true });
  }),
);

export default router;
