import { Router } from 'express';
import { authenticate, verifyUser } from '../middleware/auth.js';
import { resolveActingTenant } from '../middleware/actingTenant.js';
import { enforcePasswordExpiry } from '../middleware/passwordExpiry.js';
import { enforceSubscriptionExpiry } from '../middleware/subscriptionGuard.js';
import { resolveBranch } from '../middleware/resolveBranch.js';
import branchesRoutes from './branches.routes.js';
import { resolveTenant, resolvePublicTenant } from '../middleware/resolveTenant.js';
import { trackActivity } from '../middleware/activityTracker.js';
import { auditTrail } from '../middleware/auditTrail.js';
import { agentAuthenticate, isAgentToken } from '../middleware/agentAuth.js';
import { appDb } from '../lib/firestore.js';

// Auth routes (special — login has no tenant context yet)
import authRoutes from './auth.routes.js';

// Public routes (resolved by tenant slug in URL)
import publicRoutes from './public.routes.js';

// Public tracked-link redirect for SMS campaigns (tenant derived from the code)
import smsRedirectRoutes from './sms-redirect.routes.js';

// Private (link-only) pre-ordering — customer side (slug + unguessable token)
import privatePublicRoutes from './private-public.routes.js';
import { resolvePrivateLink } from '../middleware/resolvePrivateLink.js';
// Private pre-ordering — admin side (links, availability, refunds, calendar)
import privateOrderingRoutes from './private-ordering.routes.js';
import whatsappInboxRoutes from './whatsapp-inbox.routes.js';
import mealProgrammesRoutes from './meal-programmes.routes.js';

// Public tenants listing (no tenant context — queries central DB)
import publicTenantsRoutes from './public-tenants.routes.js';

// Public signup (no auth)
import signupRoutes from './signup.routes.js';
// Public store-application page, addressed by an unguessable lead token (no auth)
import applyRoutes from './apply.routes.js';
import renewRoutes from './renew.routes.js';
import mealOrderRoutes, { mealTerminalRouter } from './meal-order.routes.js';

// Super admin routes (separate auth)
import superAdminRoutes from './super-admin/index.js';

// Tenant-scoped routes
import usersRoutes from './users.routes.js';
import categoriesRoutes from './categories.routes.js';
import productsRoutes from './products.routes.js';
import posRoutes from './pos.routes.js';
import syncRoutes from './sync.routes.js';
import salesRoutes from './sales.routes.js';
import stockRoutes from './stock.routes.js';
import settingsRoutes from './settings.routes.js';
// Storefront Terms of Service + Refund Policy (customer acceptance before payment)
import storefrontTermsRoutes from './storefront-terms.routes.js';
import storefrontDesignRoutes from './storefront-design.routes.js';
// Customer store credit (issued on cancellation; admin-tracked redemption)
import storeCreditRoutes from './store-credit.routes.js';
import dataManagementRoutes from './data-management.routes.js';
import auditRoutes from './audit.routes.js';
import dashboardRoutes from './dashboard.routes.js';
import tablesRoutes from './tables.routes.js';
import kdsRoutes from './kds.routes.js';
// Kitchen Management
import kitchensRoutes from './kitchens.routes.js';
import ingredientsRoutes from './ingredients.routes.js';
import recipesRoutes from './recipes.routes.js';
import preparationsRoutes from './preparations.routes.js';
import wasteRoutes from './waste.routes.js';
// Customer Tiers
import customerTiersRoutes from './customer-tiers.routes.js';
import customerGroupsRoutes from './customer-groups.routes.js';
// Delivery Management
import customersRoutes from './customers.routes.js';
import deliveryZonesRoutes from './delivery-zones.routes.js';
import deliveryOrdersRoutes, { internalOrdersRouter } from './delivery-orders.routes.js';
import abandonedCheckoutsRoutes from './abandoned-checkouts.routes.js';
import driversRoutes from './drivers.routes.js';
// Finance Management
import financeCategoriesRoutes from './finance-categories.routes.js';
import financeTransactionsRoutes from './finance-transactions.routes.js';
import accountingRoutes, { internalAccountingRouter } from './accounting.routes.js';
import dailyCashRoutes from './daily-cash.routes.js';
import budgetsRoutes from './budgets.routes.js';
import vendorsRoutes from './vendors.routes.js';
import vendorInvoicesRoutes from './vendor-invoices.routes.js';
import taxRatesRoutes from './tax-rates.routes.js';
// SMS Campaign Management
import smsConfigRoutes from './sms-config.routes.js';
import smsWalletRoutes from './sms-wallet.routes.js';
import smsTemplatesRoutes from './sms-templates.routes.js';
import smsSegmentsRoutes from './sms-segments.routes.js';
import smsCampaignsRoutes from './sms-campaigns.routes.js';
import smsDashboardRoutes from './sms-dashboard.routes.js';
import smsWebhooksRoutes from './sms-webhooks.routes.js';
import waapiWebhooksRoutes from './waapi-webhooks.routes.js';
import paystackWebhooksRoutes from './paystack-webhooks.routes.js';
// Reports
import reportsRoutes from './reports.routes.js';
// Feedback Management
import feedbackRoutes from './feedback.routes.js';
// Coupons
import couponsRoutes from './coupons.routes.js';
// Credits
import creditWalletRoutes from './credit-wallet.routes.js';
// Feature Flags
import featureFlagsRoutes from './feature-flags.routes.js';
// Media
import mediaRoutes from './media.routes.js';
// Gift Packages
import giftPackagesRoutes from './gift-packages.routes.js';
// Permissions
import permissionsRoutes from './permissions.routes.js';
// Public Link Analytics
import publicLinksRoutes from './public-links.routes.js';
// Modifiers
import modifiersRoutes from './modifiers.routes.js';
// Bootstrap (single call for settings + flags + permissions)
import bootstrapRoutes from './bootstrap.routes.js';
// Settlements (restaurant payout onboarding + cash-out)
import settlementsRoutes from './settlements.routes.js';
// Automatic payouts (central collect → scheduled momo transfer to owner)
import payoutRoutes, { internalPayoutRouter } from './payout.routes.js';
// Tenant online-payment settings (own vs central Paystack + processing fee)
import paymentSettingsRoutes from './payment-settings.routes.js';
import customDomainRoutes from './custom-domain.routes.js';
// App update status (staged per-tenant "Update now" rollout)
import appRoutes from './app.routes.js';
// System Console (SYSTEM_ADMIN-only platform-staff surface)
import systemRoutes from './system.routes.js';
// Store setup progress (dashboard getting-started card; same service as the
// console's Setup card and the onboarding-agent manifest)
import setupStatusRoutes from './setup-status.routes.js';
// BYA onboarding agents — manifest/playbook surface (fba_ agent keys)
import agentRoutes from './agent.routes.js';
// Tenant-facing subscription status + renewal (in-app; replaces the hirobase portal)
import subscriptionRoutes, { internalSubscriptionRouter } from './subscription.routes.js';

const router = Router();

// ==================== Public tenants listing (no auth, no tenant context) ====================
// MUST be mounted BEFORE /public/:tenantSlug so "tenants" is not captured as a slug
router.use('/public/tenants', publicTenantsRoutes);

// ==================== Public tenant routes (resolved by slug) ====================
router.use('/public/:tenantSlug', resolvePublicTenant, publicRoutes);

// ==================== Private ordering (slug + link token, no auth) ====================
// The unguessable token is the access key; unknown/disabled tokens 404 in
// resolvePrivateLink before any data is exposed.
router.use('/p/:tenantSlug/:linkToken', resolvePublicTenant, resolvePrivateLink, privatePublicRoutes);

// ==================== Auth routes (special — login resolves tenant internally) ====================
router.use('/auth', authRoutes);

// ==================== Public signup (no auth) ====================
router.use('/signup', signupRoutes);

// ==================== Store application page (link token, no auth) ====================
// `/apply/:token` — the unguessable token IS the access key and addresses one
// lead; an unknown token 404s before anything is exposed.
router.use('/apply', applyRoutes);

// `/renew/:token` — the public renewal page the grace-period SMS links to.
// No auth (the token is the gate) and, crucially, OUTSIDE the tenant chain:
// the store opening it is mid-grace, which the subscription guard is busy
// blocking, and nobody is signed in to be resolved anyway.
router.use('/renew', renewRoutes);
// `/meal-order/:token` — an employee's own meal-ordering page (meal programmes).
router.use('/meal-order', mealOrderRoutes);
// `/meal-terminal/:key` — a fingerprint or face terminal reporting a check-in.
router.use('/meal-terminal', mealTerminalRouter);

// ==================== Super admin routes (separate auth chain) ====================
router.use('/super-admin', superAdminRoutes);

// ==================== Health check (no auth needed) ====================
router.get('/health', (_req, res) => {
  res.json({ status: 'ok', timestamp: new Date().toISOString() });
});

// Diagnostic endpoint — Firestore connectivity + tenant data
router.get('/health/db', async (req, res) => {
  try {
    const [tenantsAgg, lookupAgg] = await Promise.all([
      appDb().collection('tenants').count().get(),
      appDb().collection('tenant_email_lookups').count().get(),
    ]);
    const result: any = {
      status: 'ok',
      firestore: { tenants: tenantsAgg.data().count, emailLookups: lookupAgg.data().count },
    };
    const email = req.query.email as string;
    if (email) {
      const snap = await appDb()
        .collection('tenant_email_lookups')
        .where('emailLower', '==', email.toLowerCase())
        .get();
      const entries = snap.docs
        .map((d) => d.data() as any)
        .filter((l) => l.isActive)
        .map((l) => ({ tenantId: l.tenantId }));
      result.emailLookup = { email, found: entries.length, entries };
    }
    res.json(result);
  } catch (err: any) {
    res.status(500).json({ status: 'error', message: err.message });
  }
});

// Diagnostic endpoint — tenant chain on Firestore (lookup → subtree query)
router.get('/health/tenant', async (req, res) => {
  const slug = req.query.slug as string;
  if (!slug) return res.status(400).json({ error: 'slug query param required' });

  const steps: Record<string, any> = {};
  try {
    const snap = await appDb().collection('tenants').where('slug', '==', slug).limit(1).get();
    if (snap.empty) return res.json({ steps, error: 'Tenant not found' });
    const doc = snap.docs[0];
    const t = doc.data() as any;
    steps.tenantLookup = { id: doc.id, status: t.status };

    const root = appDb().collection('tenants').doc(doc.id);
    const [settings, products] = await Promise.all([
      root.collection('settings').doc('store').get(),
      root.collection('products').count().get(),
    ]);
    steps.hasSettings = settings.exists;
    steps.productCount = products.data().count;

    res.json({ status: 'ok', steps });
  } catch (e: any) {
    steps.finalError = e.message;
    steps.errorName = e.name;
    res.status(500).json({ status: 'error', steps });
  }
});

// ==================== SMS campaign tracked-link redirect (no auth) ====================
// Public /api/r/:code — logs an SMS-link click then 302s. Resolves the tenant from
// the opaque code (collection-group), so it lives outside the tenant-scoped chain.
router.use('/r', smsRedirectRoutes);

// ==================== Webhook routes (no auth — use signature verification) ====================
router.use('/webhooks/sms', smsWebhooksRoutes);
router.use('/webhooks/waapi', waapiWebhooksRoutes);
router.use('/webhooks/paystack', paystackWebhooksRoutes);

// ==================== Internal (no user auth — shared-secret) ====================
// Scheduled payout sweep: iterates all tenants, so it runs OUTSIDE the
// tenant-scoped chain. Driven by the payout-sweep Cloud Function.
router.use('/internal/payout', internalPayoutRouter);
// Scheduled cancel of pay-online orders the customer never paid for. Same deal:
// iterates all tenants, so it lives outside the tenant-scoped chain.
router.use('/internal/orders', internalOrdersRouter);
// Scheduled grace-period SMS reminders: iterates all tenants, same deal.
router.use('/internal/subscription', internalSubscriptionRouter);
// Scheduled ledger auto-posting (Finance accounting): iterates all tenants with
// the `finance_accounting` feature on, same deal.
router.use('/internal/accounting', internalAccountingRouter);

// ==================== All tenant-scoped routes ====================
// Apply the middleware chain ONCE here:
// 1. authenticate — decode JWT, extract tenantId
// 2. trackActivity — bump lastActivityAt (BEFORE the acting-tenant override so a
//    support session never pollutes the target tenant's activity signal)
// 3. resolveActingTenant — SYSTEM_ADMIN-only x-acting-tenant header: retarget the
//    request at another tenant (support/console). No-op for everyone else.
// 4. resolveTenant — look up tenant, set Firestore AsyncLocalStorage context
// 5. verifyUser — read the tenant's Firestore user doc to verify it exists and is
//    active (synthesized from the real identity while acting on another tenant)
// 6. enforcePasswordExpiry — block (403 PASSWORD_EXPIRED) when the tenant's password
//    policy has elapsed for this user. Mounted here (not on /auth, above) so the
//    change-password/me/logout recovery endpoints stay reachable while expired.
// 7. resolveBranch — resolve the active branch (default "Main" unless multi-branch
//    is enabled) and stash it on the tenant context for branch-scoped reads/writes
// 8. enforceSubscriptionExpiry — runs LAST so the active branch is resolved: a
//    PER_BRANCH-billing store blocks only the lapsed branch (its x-branch-id),
//    while CENTRAL billing blocks the whole tenant as before. Exempts
//    /subscription, /system and SYSTEM_ADMIN so a paused store can still pay and
//    platform staff can still fix dates.
// Two parallel chains, dispatched by credential type:
//  - HUMANS (Firebase ID tokens): the exact 8-step chain, byte-identical to
//    what it always was;
//  - ONBOARDING AGENTS (fba_ keys, BYA): agentAuthenticate replaces the
//    Firebase steps and FORCES the key's tenant (no resolveActingTenant — an
//    x-acting-tenant header is inert), the synthetic principal replaces
//    verifyUser, and password expiry doesn't apply to keys. resolveTenant
//    still runs, so the PENDING_SETUP/SUSPENDED/ARCHIVED guards hold for
//    agents; so does the subscription guard (the agent role is ADMIN, never
//    the SYSTEM_ADMIN exemption).
const humanChain = Router();
humanChain.use(authenticate, trackActivity, resolveActingTenant, resolveTenant, verifyUser, enforcePasswordExpiry, resolveBranch, enforceSubscriptionExpiry);

const agentChain = Router();
agentChain.use(agentAuthenticate, trackActivity, resolveTenant, resolveBranch, enforceSubscriptionExpiry);

router.use((req, res, next) =>
  isAgentToken(req) ? agentChain(req, res, next) : humanChain(req, res, next)
);

// 4. auditTrail — record every successful mutating request to the tenant's
//    audit_logs (best-effort; never blocks the request).
router.use(auditTrail);

router.use('/audit', auditRoutes);
router.use('/bootstrap', bootstrapRoutes);
router.use('/branches', branchesRoutes);
router.use('/users', usersRoutes);
router.use('/categories', categoriesRoutes);
router.use('/products', productsRoutes);
router.use('/pos', posRoutes);
router.use('/sync', syncRoutes);
router.use('/sales', salesRoutes);
router.use('/stock', stockRoutes);
router.use('/settings', settingsRoutes);
// Storefront Terms of Service + Refund Policy (owner-editable; customer accepts at checkout)
router.use('/storefront-terms', storefrontTermsRoutes);
router.use('/storefront-design', storefrontDesignRoutes);
// Customer store credit (list, mark-served) — issued on cancellation
router.use('/store-credit', storeCreditRoutes);
router.use('/data-management', dataManagementRoutes);
router.use('/dashboard', dashboardRoutes);
router.use('/tables', tablesRoutes);
router.use('/kds', kdsRoutes);
// Kitchen Management
router.use('/kitchens', kitchensRoutes);
router.use('/ingredients', ingredientsRoutes);
router.use('/recipes', recipesRoutes);
router.use('/preparations', preparationsRoutes);
router.use('/waste', wasteRoutes);
// Customer Tiers
router.use('/customer-tiers', customerTiersRoutes);
// Customer Groups (manually-assigned labels; selectable as SMS audiences)
router.use('/customer-groups', customerGroupsRoutes);
// Delivery Management
router.use('/customers', customersRoutes);
router.use('/delivery-zones', deliveryZonesRoutes);
router.use('/delivery-orders', deliveryOrdersRoutes);
router.use('/abandoned-checkouts', abandonedCheckoutsRoutes);
router.use('/drivers', driversRoutes);
// Finance Management
router.use('/finance-categories', financeCategoriesRoutes);
router.use('/finance-transactions', financeTransactionsRoutes);
// Double-entry ledger (feature `finance_accounting`, OFF by default)
router.use('/accounting', accountingRoutes);
router.use('/daily-cash', dailyCashRoutes);
router.use('/budgets', budgetsRoutes);
router.use('/vendors', vendorsRoutes);
router.use('/vendor-invoices', vendorInvoicesRoutes);
router.use('/tax-rates', taxRatesRoutes);
// SMS Campaign Management
router.use('/sms/config', smsConfigRoutes);
router.use('/sms/wallet', smsWalletRoutes);
router.use('/sms/templates', smsTemplatesRoutes);
router.use('/sms/segments', smsSegmentsRoutes);
router.use('/sms/campaigns', smsCampaignsRoutes);
router.use('/sms/dashboard', smsDashboardRoutes);
// Reports
router.use('/reports', reportsRoutes);
// Feedback Management
router.use('/feedback', feedbackRoutes);
// Coupons
router.use('/coupons', couponsRoutes);
// Credits
router.use('/credits', creditWalletRoutes);
// Feature Flags
router.use('/feature-flags', featureFlagsRoutes);
// Media
router.use('/media', mediaRoutes);
// Gift Packages
router.use('/gift-packages', giftPackagesRoutes);
// Permissions
router.use('/permissions', permissionsRoutes);
// Public Link Analytics
router.use('/public-links', publicLinksRoutes);
// Private (link-only) pre-ordering admin
router.use('/private-ordering', privateOrderingRoutes);
// WhatsApp inbox (feature `whatsapp_inbox`, OFF by default)
router.use('/whatsapp-inbox', whatsappInboxRoutes);
// Meal programmes (feature `meal_programmes`, OFF by default)
router.use('/meal-programmes', mealProgrammesRoutes);
// Modifiers
router.use('/modifiers', modifiersRoutes);
// Settlements
router.use('/settlements', settlementsRoutes);
// Automatic payouts (tenant admin config + history)
router.use('/payout', payoutRoutes);
// Online-payment settings (own/central Paystack + processing fee)
router.use('/payment-settings', paymentSettingsRoutes);
// Subscription status + renewal (exempt from the expiry guard by path)
router.use('/subscription', subscriptionRoutes);
// Store setup progress (owner-visible onboarding checklist)
router.use('/setup-status', setupStatusRoutes);
// BYA onboarding agents — manifest/playbook (also reachable by staff via
// x-acting-tenant for preview; agents themselves ride the agent chain)
router.use('/agent', agentRoutes);
// Custom domain / white-label (read for admins; attach/verify/remove SYSTEM_ADMIN-only)
router.use('/custom-domain', customDomainRoutes);
// App update status
router.use('/app', appRoutes);
// System Console (SYSTEM_ADMIN-only)
router.use('/system', systemRoutes);

export default router;
