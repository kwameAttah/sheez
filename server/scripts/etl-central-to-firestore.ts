/**
 * One-time ETL: central Postgres → Firestore (platform/central tables).
 *
 * Idempotent and ID-preserving — re-running re-syncs each doc by its Postgres id,
 * so it's safe to run repeatedly (e.g. a final delta sync at cutover).
 *
 * Reads CENTRAL_DATABASE_URL (via centralPrisma) and writes the `sheez`
 * Firestore project (via appDb). See docs/firestore-migration/DATA_MODEL.md.
 *
 * Usage (from server/):
 *   CENTRAL_DATABASE_URL=... GOOGLE_APPLICATION_CREDENTIALS=/path/to/sheez-sa.json \
 *     npx tsx scripts/etl-central-to-firestore.ts            # all tables
 *   npx tsx scripts/etl-central-to-firestore.ts superAdmins plans   # subset
 *
 * ⚠️  Run the full ETL immediately before the code cutover, then a final delta
 *     sync right after deploy, to capture rows written during the window.
 */
import { config as loadDotenv } from 'dotenv';
import { resolve } from 'path';
import { Timestamp, type Firestore } from 'firebase-admin/firestore';

loadDotenv({ path: resolve(__dirname, '../.env') });

import centralPrisma from '../src/lib/central-prisma.js';
import { appDb } from '../src/lib/firestore.js';

// ─── helpers ────────────────────────────────────────────────────────────────
const ts = (d: Date | null | undefined): Timestamp | null => (d ? Timestamp.fromDate(d) : null);

/** GHS decimal (number | Prisma.Decimal | string) → integer cents, no float bugs. */
function toCents(value: number | string | { toString(): string } | null | undefined): number {
  if (value === null || value === undefined) return 0;
  const str = typeof value === 'string' ? value.trim() : value.toString().trim();
  const neg = str.startsWith('-');
  const body = neg ? str.slice(1) : str;
  if (!/^\d+(\.\d+)?$/.test(body)) return 0;
  const [whole, frac = ''] = body.split('.');
  const cents = Number(whole) * 100 + Number((frac + '00').slice(0, 2));
  return neg ? -cents : cents;
}

/** Write docs in ≤450-op batches, doc id = row id (overwrite — idempotent). */
async function writeAll(
  db: Firestore,
  collection: string,
  rows: Array<{ id: string; data: Record<string, unknown> }>,
): Promise<number> {
  const col = db.collection(collection);
  for (let i = 0; i < rows.length; i += 450) {
    const slice = rows.slice(i, i + 450);
    const batch = db.batch();
    for (const r of slice) batch.set(col.doc(r.id), r.data); // overwrite
    await batch.commit();
  }
  return rows.length;
}

// ─── per-table ETL ──────────────────────────────────────────────────────────
const migrations: Record<string, () => Promise<number>> = {
  async superAdmins() {
    const rows = await centralPrisma.superAdmin.findMany();
    const db = appDb();
    return writeAll(
      db,
      'platform_super_admins',
      rows.map((s) => ({
        id: s.id,
        data: {
          email: s.email,
          emailLower: s.email.toLowerCase(),
          password: s.password, // bcrypt hash — preserved
          name: s.name,
          role: s.role,
          isActive: s.isActive,
          mustChangePassword: s.mustChangePassword,
          mfaEnabled: s.mfaEnabled,
          mfaSecret: s.mfaSecret ?? null,
          lastLoginAt: ts(s.lastLoginAt),
          createdAt: ts(s.createdAt),
          updatedAt: ts(s.updatedAt),
        },
      })),
    );
  },

  async plans() {
    const rows = await centralPrisma.plan.findMany();
    return writeAll(
      appDb(),
      'platform_plans',
      rows.map((p) => ({
        id: p.id,
        data: {
          tier: p.tier,
          name: p.name,
          description: p.description ?? null,
          billingModel: p.billingModel,
          monthlyPriceCents: toCents(p.monthlyPrice),
          annualPriceCents: toCents(p.annualPrice),
          trialDays: p.trialDays,
          trialCredits: p.trialCredits,
          maxUsers: p.maxUsers,
          maxProducts: p.maxProducts,
          maxSmsPerMonth: p.maxSmsPerMonth,
          features: p.features ?? null,
          isActive: p.isActive,
          sortOrder: p.sortOrder,
          createdAt: ts(p.createdAt),
          updatedAt: ts(p.updatedAt),
        },
      })),
    );
  },

  async subscriptions() {
    const rows = await centralPrisma.subscription.findMany();
    return writeAll(
      appDb(),
      'platform_subscriptions',
      rows.map((s) => ({
        id: s.id,
        data: {
          tenantId: s.tenantId,
          planId: s.planId,
          billingCycle: s.billingCycle,
          status: s.status,
          currentPeriodStart: ts(s.currentPeriodStart),
          currentPeriodEnd: ts(s.currentPeriodEnd),
          paystackSubscriptionCode: s.paystackSubscriptionCode ?? null,
          paystackCustomerCode: s.paystackCustomerCode ?? null,
          cancelledAt: ts(s.cancelledAt),
          cancelReason: s.cancelReason ?? null,
          createdAt: ts(s.createdAt),
          updatedAt: ts(s.updatedAt),
        },
      })),
    );
  },

  async billingPayments() {
    const rows = await centralPrisma.billingPayment.findMany();
    return writeAll(
      appDb(),
      'billing_payments',
      rows.map((b) => ({
        id: b.id,
        data: {
          subscriptionId: b.subscriptionId,
          amountCents: toCents(b.amount),
          currency: b.currency,
          paystackReference: b.paystackReference ?? null,
          periodStart: ts(b.periodStart),
          periodEnd: ts(b.periodEnd),
          paidAt: ts(b.paidAt),
          metadata: b.metadata ?? null,
          createdAt: ts(b.createdAt),
        },
      })),
    );
  },

  async platformFeatures() {
    const rows = await centralPrisma.platformFeature.findMany();
    return writeAll(
      appDb(),
      'platform_features',
      rows.map((f) => ({
        id: f.id,
        data: {
          key: f.key,
          name: f.name,
          description: f.description ?? null,
          group: f.group,
          isDefault: f.isDefault,
          sortOrder: f.sortOrder,
          createdAt: ts(f.createdAt),
          updatedAt: ts(f.updatedAt),
        },
      })),
    );
  },

  async tenantFeatures() {
    const rows = await centralPrisma.tenantFeature.findMany();
    return writeAll(
      appDb(),
      'tenant_features',
      rows.map((f) => ({
        // Composite id to match featureService.toggle + provisioning upserts.
        id: `${f.tenantId}__${f.platformFeatureId}`,
        data: {
          tenantId: f.tenantId,
          platformFeatureId: f.platformFeatureId,
          enabled: f.enabled,
          enabledBy: f.enabledBy ?? null,
          createdAt: ts(f.createdAt),
          updatedAt: ts(f.updatedAt),
        },
      })),
    );
  },

  async tenantEmailLookups() {
    const rows = await centralPrisma.tenantEmailLookup.findMany();
    return writeAll(
      appDb(),
      'tenant_email_lookups',
      rows.map((l) => ({
        id: l.id,
        data: {
          email: l.email,
          emailLower: l.email.toLowerCase(),
          tenantId: l.tenantId,
          userId: l.userId,
          role: l.role,
          isActive: l.isActive,
          createdAt: ts(l.createdAt),
          updatedAt: ts(l.updatedAt),
        },
      })),
    );
  },

  async impersonationSessions() {
    const rows = await centralPrisma.impersonationSession.findMany();
    return writeAll(
      appDb(),
      'impersonation_sessions',
      rows.map((s) => ({
        id: s.id,
        data: {
          superAdminId: s.superAdminId,
          tenantId: s.tenantId,
          tenantUserId: s.tenantUserId,
          reason: s.reason,
          startedAt: ts(s.startedAt),
          endedAt: ts(s.endedAt),
          ipAddress: s.ipAddress ?? null,
        },
      })),
    );
  },

  async platformConfig() {
    const cfg = await centralPrisma.platformConfig.findUnique({ where: { id: 'singleton' } });
    if (!cfg) return 0;
    return writeAll(appDb(), 'platform_config', [
      {
        id: 'singleton',
        data: {
          platformName: cfg.platformName,
          defaultCurrency: cfg.defaultCurrency,
          supportEmail: cfg.supportEmail ?? null,
          smsGatewayKeys: cfg.smsGatewayKeys ?? null, // already encrypted
          paystackGatewayKeys: cfg.paystackGatewayKeys ?? null, // already encrypted
          globalFeatures: cfg.globalFeatures ?? null,
          metadata: cfg.metadata ?? null,
          updatedAt: ts(cfg.updatedAt),
        },
      },
    ]);
  },

  async creditPricing() {
    const rows = await centralPrisma.creditPricing.findMany();
    return writeAll(
      appDb(),
      'platform_credit_pricing',
      rows.map((c) => ({
        id: c.id,
        data: {
          actionKey: c.actionKey,
          name: c.name,
          description: c.description ?? null,
          creditsRequired: c.creditsRequired,
          isActive: c.isActive,
          sortOrder: c.sortOrder,
          createdAt: ts(c.createdAt),
          updatedAt: ts(c.updatedAt),
        },
      })),
    );
  },

  async creditPackages() {
    const rows = await centralPrisma.creditPackage.findMany();
    return writeAll(
      appDb(),
      'platform_credit_packages',
      rows.map((p) => ({
        id: p.id,
        data: {
          name: p.name,
          credits: p.credits,
          priceCents: toCents(p.price),
          bonusCredits: p.bonusCredits,
          isActive: p.isActive,
          isPopular: p.isPopular,
          sortOrder: p.sortOrder,
          createdAt: ts(p.createdAt),
          updatedAt: ts(p.updatedAt),
        },
      })),
    );
  },

  async tenantCreditAdjustments() {
    const rows = await centralPrisma.tenantCreditAdjustment.findMany();
    return writeAll(
      appDb(),
      'tenant_credit_adjustments',
      rows.map((a) => ({
        id: a.id,
        data: {
          tenantId: a.tenantId,
          amount: a.amount, // credits (int)
          reason: a.reason,
          superAdminId: a.superAdminId,
          createdAt: ts(a.createdAt),
        },
      })),
    );
  },

  async tenantSmsWalletAdjustments() {
    const rows = await centralPrisma.tenantSmsWalletAdjustment.findMany();
    return writeAll(
      appDb(),
      'tenant_sms_wallet_adjustments',
      rows.map((a) => ({
        id: a.id,
        data: {
          tenantId: a.tenantId,
          amountCents: toCents(a.amount),
          reason: a.reason,
          superAdminId: a.superAdminId,
          createdAt: ts(a.createdAt),
        },
      })),
    );
  },

  async auditLogs() {
    const rows = await centralPrisma.platformAuditLog.findMany();
    return writeAll(
      appDb(),
      'platform_audit_logs',
      rows.map((l) => ({
        id: l.id,
        data: {
          category: l.category,
          action: l.action,
          description: l.description ?? null,
          superAdminId: l.superAdminId ?? null,
          tenantId: l.tenantId ?? null,
          impersonatedUserId: l.impersonatedUserId ?? null,
          previousValue: l.previousValue ?? null,
          newValue: l.newValue ?? null,
          ipAddress: l.ipAddress ?? null,
          createdAt: ts(l.createdAt),
        },
      })),
    );
  },

  async leads() {
    const rows = await centralPrisma.signUpLead.findMany();
    return writeAll(
      appDb(),
      'sign_up_leads',
      rows.map((l) => ({
        id: l.id,
        data: {
          name: l.name,
          nameLower: l.name.toLowerCase(),
          company: l.company,
          companyLower: l.company.toLowerCase(),
          phone: l.phone,
          businessType: l.businessType,
          status: l.status,
          notes: l.notes ?? null,
          createdAt: ts(l.createdAt),
          updatedAt: ts(l.updatedAt),
        },
      })),
    );
  },

  async devices() {
    const rows = await centralPrisma.tenantDevice.findMany();
    return writeAll(
      appDb(),
      'tenant_devices',
      rows.map((d) => ({
        id: d.id,
        data: {
          tenantId: d.tenantId,
          type: d.type,
          brand: d.brand,
          color: d.color ?? null,
          serialNumber: d.serialNumber ?? null,
          datePurchased: ts(d.datePurchased),
          amount: d.amount ?? null,
          otherSpecs: d.otherSpecs ?? null,
          image: d.image ?? null,
          note: d.note ?? null,
          createdAt: ts(d.createdAt),
          updatedAt: ts(d.updatedAt),
        },
      })),
    );
  },

  // Re-sync the tenant docs from central (status/limits/owner). Tenants already
  // exist in Firestore from provisioning; this is a safety delta. dbUrl is NOT
  // copied (the per-tenant Postgres schema is gone).
  async tenants() {
    const rows = await centralPrisma.tenant.findMany();
    const db = appDb();
    const col = db.collection('tenants');
    for (let i = 0; i < rows.length; i += 450) {
      const slice = rows.slice(i, i + 450);
      const batch = db.batch();
      for (const t of slice) {
        batch.set(
          col.doc(t.id),
          {
            id: t.id,
            slug: t.slug,
            name: t.name,
            status: t.status,
            ownerEmail: t.ownerEmail,
            maxUsers: t.maxUsers,
            maxProducts: t.maxProducts,
            schemaVersion: t.schemaVersion,
            trialEndsAt: ts(t.trialEndsAt),
            suspendedAt: ts(t.suspendedAt),
            suspendedReason: t.suspendedReason ?? null,
            archivedAt: ts(t.archivedAt),
            lastActivityAt: ts(t.lastActivityAt),
            metadata: t.metadata ?? null,
            createdAt: ts(t.createdAt),
            updatedAt: ts(t.updatedAt),
          },
          { merge: true }, // merge — don't clobber fields written by the app
        );
      }
      await batch.commit();
    }
    return rows.length;
  },
};

// Run order: parents before children (referential clarity; ids are preserved
// regardless, so order isn't strictly required).
const ORDER = [
  'superAdmins',
  'plans',
  'tenants',
  'subscriptions',
  'billingPayments',
  'platformFeatures',
  'tenantFeatures',
  'tenantEmailLookups',
  'impersonationSessions',
  'platformConfig',
  'creditPricing',
  'creditPackages',
  'tenantCreditAdjustments',
  'tenantSmsWalletAdjustments',
  'auditLogs',
  'leads',
  'devices',
];

async function main() {
  const requested = process.argv.slice(2);
  const tables = requested.length ? requested : ORDER;

  console.log(`ETL central Postgres → Firestore: ${tables.join(', ')}\n`);
  const results: Array<{ table: string; count: number; ok: boolean; error?: string }> = [];

  for (const table of tables) {
    const fn = migrations[table];
    if (!fn) {
      results.push({ table, count: 0, ok: false, error: 'unknown table' });
      continue;
    }
    try {
      const count = await fn();
      results.push({ table, count, ok: true });
      console.log(`  ✅ ${table}: ${count}`);
    } catch (err) {
      const error = err instanceof Error ? err.message : String(err);
      results.push({ table, count: 0, ok: false, error });
      console.error(`  ❌ ${table}: ${error}`);
    }
  }

  const failed = results.filter((r) => !r.ok);
  console.log(`\nDone. ${results.length - failed.length}/${results.length} tables ok.`);
  if (failed.length) {
    console.error('Failed:', failed.map((f) => `${f.table} (${f.error})`).join('; '));
    process.exit(1);
  }
  await centralPrisma.$disconnect();
}

main().catch((err) => {
  console.error('ETL crashed:', err);
  process.exit(2);
});
