/**
 * The BYA onboarding agent's playbook — shared verbatim by the REST manifest
 * (GET /api/agent/manifest) and the MCP get_manifest tool so the two surfaces
 * can never drift apart in what they tell an agent to do.
 */

export const AGENT_WORKFLOW: readonly string[] = [
  'Read this manifest, then the setup block: you are DONE when every required item is done except those with audience "staff" (those are platform-staff-only).',
  'Collect the menu source from the operator (photos, PDF, spreadsheet or pasted text) and draft the catalog: categories, product names, prices in the store currency, short descriptions.',
  'Show the operator the full draft and get an explicit YES before writing anything.',
  'Write categories first, then products. The product price field is sellingPrice, a decimal in the store currency.',
  'Add photos: source or generate one image per product, upload it, then attach the returned URL to the product.',
  'Polish identity: store name/address/phone, receipt header/footer, and the logo when one was provided.',
  'Re-check the setup status and report what remains, item by item.',
];

export const AGENT_GUARDRAILS: readonly string[] = [
  'Never invent prices, products or descriptions that are not in the source material — ask the operator instead.',
  'Get explicit operator confirmation of the drafted catalog BEFORE the first write.',
  'Billing, subscription, payments, payouts and wallets are platform-staff-only. They are not in your surface; never attempt them.',
  'DELETE only entities you created in this session, to fix your own mistakes.',
  'A 401 means the key expired or was revoked — stop and ask staff for a fresh one. A 403 means the endpoint is off-limits — do not retry it.',
  'Every write you make is audit-logged against the store and the platform.',
];
