import { Router } from 'express';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requireAdmin } from '../middleware/roleGuard.js';
import { getTenantId } from '../lib/tenant-context.js';
import { appDb } from '../lib/firestore.js';
import { setupStatusService } from '../services/setup-status.service.js';
import {
  AGENT_RATE_LIMIT_PER_MINUTE,
  AGENT_SETTINGS_KEYS,
} from '../middleware/agentAuth.js';
import { AGENT_GUARDRAILS, AGENT_WORKFLOW } from '../mcp/agent-playbook.js';

/**
 * The onboarding agent's home surface. GET /api/agent/manifest is the FIRST
 * call a BYA agent makes: it returns the focused playbook — who the store is,
 * what's left to set up (live checklist), exactly which endpoints the key can
 * use and how, and the guardrails. Platform staff can preview the same
 * manifest from the console via x-acting-tenant.
 *
 * KEEP the endpoints list in sync with the ALLOWLIST in middleware/agentAuth.ts
 * — the manifest documents the gate, it doesn't define it.
 */

const router = Router();

// REST-specific elaborations appended to the shared playbook steps.
const WORKFLOW = AGENT_WORKFLOW.map((step, i) => {
  if (i === 3)
    return `${step} Use POST /api/categories then POST /api/products (or POST /api/products/bulk-import when the source is already CSV/XLSX).`;
  if (i === 4)
    return `${step} POST /api/media/upload (multipart field "file", body field folder="products"), then PUT /api/products/{id} with {"image": "<returned url>"}.`;
  if (i === 5) return `${step} PUT /api/settings (allowed keys only); POST /api/settings/logo.`;
  return step;
});

const GUARDRAILS = AGENT_GUARDRAILS;

router.get(
  '/manifest',
  requireAdmin,
  asyncHandler(async (req, res) => {
    const tenantId = getTenantId();
    const root = appDb().collection('tenants').doc(tenantId);
    const [tenantSnap, settingsSnap, setup] = await Promise.all([
      root.get(),
      root.collection('settings').doc('store').get(),
      setupStatusService.compute(tenantId),
    ]);
    const tenant = (tenantSnap.data() ?? {}) as { name?: string; slug?: string };
    const settings = (settingsSnap.data() ?? {}) as {
      name?: string;
      currency?: string;
      currencySymbol?: string;
    };

    const allowedSettingsKeys = [...AGENT_SETTINGS_KEYS].join(', ');
    res.json({
      success: true,
      data: {
        store: {
          tenantId,
          slug: tenant.slug ?? req.tenantSlug ?? null,
          name: settings.name ?? tenant.name ?? null,
          currency: settings.currency ?? 'GHS',
          currencySymbol: settings.currencySymbol ?? 'GH₵',
        },
        agent: req.agentKey
          ? {
              keyName: req.agentKey.name,
              rateLimitPerMinute: AGENT_RATE_LIMIT_PER_MINUTE,
            }
          : null,
        setup,
        workflow: WORKFLOW,
        endpoints: [
          { method: 'GET', path: '/api/agent/manifest', notes: 'This document, with the LIVE setup checklist. Re-fetch to re-check progress.' },
          { method: 'GET', path: '/api/setup-status', notes: 'Owner-visible slice of the checklist (staff-only items filtered out).' },
          { method: 'GET', path: '/api/categories', notes: 'List categories.' },
          { method: 'POST', path: '/api/categories', bodyExample: { name: 'Smoothies', color: '#7A2430', sortOrder: 10 }, notes: 'Create a category; products reference its id as categoryId.' },
          { method: 'PUT', path: '/api/categories/{id}', notes: 'Rename / recolor / reorder.' },
          { method: 'DELETE', path: '/api/categories/{id}', notes: 'Only for categories you created in error this session.' },
          { method: 'GET', path: '/api/products', notes: 'List products. Supports ?search= &page= &limit=.' },
          { method: 'POST', path: '/api/products', bodyExample: { name: 'Mango Tango Smoothie', sellingPrice: 45, categoryId: '<category id>', description: 'Mango, pineapple, ginger.', trackStock: false }, notes: 'sellingPrice is a DECIMAL in the store currency (45 = GH₵45.00). Never invent a price.' },
          { method: 'POST', path: '/api/products/bulk-import', notes: 'multipart/form-data, field "file": a CSV/XLSX with flexible headers (name, price, category, …). Categories are matched by name but NOT auto-created — create them first.' },
          { method: 'PUT', path: '/api/products/{id}', bodyExample: { image: 'https://…' }, notes: 'Attach an uploaded image URL, or fix price/description.' },
          { method: 'DELETE', path: '/api/products/{id}', notes: 'Only for products you created in error this session.' },
          { method: 'POST', path: '/api/media/upload', notes: 'multipart/form-data: file=<image>, folder="products", alt="<dish name>". Returns the hosted URL to PUT onto the product.' },
          { method: 'GET', path: '/api/media', notes: 'List the media library.' },
          { method: 'GET', path: '/api/settings', notes: 'Current store settings.' },
          { method: 'PUT', path: '/api/settings', bodyExample: { receiptHeader: 'Thank you — see you soon!' }, notes: `Allowed keys ONLY: ${allowedSettingsKeys}. Anything else is rejected.` },
          { method: 'POST', path: '/api/settings/logo', bodyExample: { logo: 'data:image/png;base64,…' }, notes: 'Set the store logo from a base64 data URL.' },
          { method: 'GET', path: '/api/customers', notes: 'List customers.' },
          { method: 'POST', path: '/api/customers/import/commit', bodyExample: { rows: [{ name: 'Ama Mensah', phone: '0241234567' }] }, notes: 'Bulk-add customers the operator provides (name + phone).' },
        ],
        guardrails: GUARDRAILS,
      },
    });
  }),
);

export default router;
