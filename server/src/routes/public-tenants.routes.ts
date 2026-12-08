import { Router } from 'express';
import { asyncHandler } from '../middleware/errorHandler.js';
import { appDb } from '../lib/firestore.js';
import { marketplaceService } from '../services/marketplace.service.js';

const router = Router();

/**
 * GET /api/public/tenants
 *
 * The restaurant directory for Asetena's consumer app (no auth). Tenants + their
 * store settings live in Firestore.
 *
 * GATED ON MARKETPLACE DISCOVERABILITY — the same per-store, staff-only,
 * default-OFF flag the vendor MCP uses. This listing and the MCP are two views
 * of one question ("which of our stores may Asetena show?"), and they have to
 * answer it identically: a store hidden from dish search but still listed here
 * is discoverable by anyone who reads the directory.
 *
 * It used to list every ACTIVE/TRIAL tenant, so switching this on takes the
 * directory to empty until staff publish stores in Console → Marketplace. That
 * is the intended default: being on Sheez is not the same as agreeing to
 * take orders from strangers.
 *
 * `listDiscoverable` already excludes the platform's own tenant and anything not
 * ACTIVE/TRIAL, so the old status filter and `isPlatformTenantData` check are
 * inside the gate rather than repeated here.
 */
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const discoverable = await marketplaceService.listDiscoverable();
    if (!discoverable.length) return res.json([]);

    const results = await Promise.allSettled(
      discoverable.map(async ({ tenant, config }) => {
        const [tenantDoc, settingsDoc] = await Promise.all([
          appDb().collection('tenants').doc(tenant.id).get(),
          appDb().collection('tenants').doc(tenant.id).collection('settings').doc('store').get(),
        ]);
        const tenantData = (tenantDoc.data() ?? {}) as any;
        const settings = settingsDoc.exists ? (settingsDoc.data() as any) : null;

        const meta =
          tenantData.metadata && typeof tenantData.metadata === 'object'
            ? (tenantData.metadata as Record<string, unknown>)
            : {};

        return {
          id: tenant.id,
          slug: tenant.slug,
          name: settings?.name || tenant.name,
          description: (meta.description as string) || null,
          logo: settings?.logo || null,
          address: settings?.address || null,
          phone: settings?.phone || null,
          cuisineType: (meta.cuisineType as string) || null,
          // The marketplace listing is authoritative where it has been filled
          // in — it is what the shop is published as — and the old `metadata`
          // values remain the fallback so nothing regresses for a store whose
          // listing carries only the discoverability flag.
          area: config.area,
          city: config.city,
          region: config.region,
          location:
            config.lat !== null && config.lng !== null
              ? { lat: config.lat, lng: config.lng }
              : null,
          deliveryFee:
            config.deliveryFeePesewas !== null
              ? config.deliveryFeePesewas / 100
              : typeof meta.deliveryFee === 'number'
                ? meta.deliveryFee
                : 0,
          rating: config.rating ?? (typeof meta.rating === 'number' ? meta.rating : 0),
          reviewCount: typeof meta.reviewCount === 'number' ? meta.reviewCount : 0,
          isOpen: typeof meta.isOpen === 'boolean' ? meta.isOpen : true,
        };
      }),
    );

    const restaurants = results
      .filter((r): r is PromiseFulfilledResult<any> => r.status === 'fulfilled')
      .map((r) => r.value);

    res.json(restaurants);
  }),
);

export default router;
