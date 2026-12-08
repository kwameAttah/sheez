import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { UserRole } from '../constants/enums.js';

/**
 * Per-store onboarding progress — the single definition of "set up" shared by
 * the System Console's Setup card, the tenant dashboard's getting-started card
 * and the AI-agent manifest (the onboarding agent works until this is green).
 *
 * Takes an explicit tenantId and reads via appDb() (no tenant-context
 * dependency) so every surface can call it: console (x-acting-tenant), tenant
 * chain, agent chain, MCP tools. Costs are bounded: one count() aggregate, two
 * projected reads (users; products.image — bounded by the plan's maxProducts),
 * a limit(1) key-only sales probe and three doc gets — computed on demand for
 * ONE store, never joined into the Stores list.
 */

export interface SetupItem {
  key: string;
  label: string;
  done: boolean;
  required: boolean;
  /** Who can action it: platform staff, the store's admins, or either. */
  audience: 'staff' | 'owner' | 'both';
  hint: string;
}

export interface SetupStatus {
  tenantId: string;
  requiredDone: number;
  requiredTotal: number;
  /** Every REQUIRED item done. */
  complete: boolean;
  items: SetupItem[];
  /**
   * Live size signals so the console's Setup card can show seeding progress
   * ("Products added · 37 so far") while a BYA agent works the store — and
   * photo coverage for the assign-images flow.
   */
  counts: { categories: number; products: number; productsWithoutImage: number };
}

// The receipt lines seedTenantFirestore writes — "customized" means changed.
const SEEDED_RECEIPT_HEADER = 'Thank you for shopping with us!';
const SEEDED_RECEIPT_FOOTER = 'Visit again soon!';

export const setupStatusService = {
  async compute(tenantId: string): Promise<SetupStatus> {
    const root = appDb().collection('tenants').doc(tenantId);
    const [tenantSnap, settingsSnap, productsSnap, categories, usersSnap, salesSnap, walletSnap] =
      await Promise.all([
        root.get(),
        root.collection('settings').doc('store').get(),
        // Projected read (bounded by the plan's maxProducts): gives BOTH the
        // total and the photo-coverage count in one query.
        root.collection('products').select('image').get(),
        root.collection('categories').count().get(),
        root.collection('users').select('role', 'isActive', 'lastLoginAt').get(),
        // Key-only probe: sales can be huge, so never count() — one doc settles it.
        root.collection('sales').select().limit(1).get(),
        root.collection('sms_wallet').doc('wallet').get(),
      ]);
    if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');

    const productTotal = productsSnap.size;
    // '' counts as missing too — the tenant product editor clears images by
    // sending an empty string rather than null.
    const productsWithoutImage = productsSnap.docs.filter(
      (d) => !(d.data() as { image?: string | null }).image,
    ).length;

    const tenant = tenantSnap.data() as { billing?: { expiresAt?: unknown } | null };
    const settings = (settingsSnap.data() ?? {}) as {
      address?: string | null;
      phone?: string | null;
      logo?: string | null;
      receiptHeader?: string | null;
      receiptFooter?: string | null;
    };
    const staff = usersSnap.docs
      .map((d) => d.data() as { role?: string; isActive?: boolean; lastLoginAt?: unknown })
      .filter((u) => u.role !== UserRole.SYSTEM_ADMIN && u.isActive !== false);

    const items: SetupItem[] = [
      {
        key: 'billing_line',
        label: 'Set the billing line (trial or subscription)',
        done: Boolean(tenant.billing?.expiresAt),
        required: true,
        audience: 'staff',
        hint: 'System Console → Subscription. Until saved the store reads "Unconfigured" and expiry is never enforced.',
      },
      {
        key: 'owner_login',
        label: 'Owner has signed in',
        done: staff.some((u) => u.lastLoginAt != null),
        required: true,
        audience: 'both',
        hint: 'Send the owner their email and temporary password; first login forces a change.',
      },
      {
        key: 'categories',
        label: 'Menu categories created',
        done: categories.data().count > 0,
        required: true,
        audience: 'both',
        hint: 'Products → Categories, or let the onboarding agent seed the catalog.',
      },
      {
        key: 'products',
        label: 'Products added',
        done: productTotal > 0,
        required: true,
        audience: 'both',
        hint: 'Products → Add or bulk import. The POS and storefront are empty without them.',
      },
      {
        key: 'product_photos',
        label: 'Product photos added',
        done: productTotal > 0 && productsWithoutImage === 0,
        required: false,
        audience: 'both',
        hint:
          productTotal === 0
            ? 'Add products first — then assign photos from the platform image library.'
            : 'Assign photos from the platform image library (tap here in the console), or let the onboarding agent generate them.',
      },
      {
        key: 'store_details',
        label: 'Store contact details set',
        done: Boolean(settings.address || settings.phone),
        required: true,
        audience: 'both',
        hint: 'Settings → Store: address and phone appear on receipts and the storefront.',
      },
      {
        key: 'logo',
        label: 'Logo uploaded',
        done: Boolean(settings.logo),
        required: false,
        audience: 'both',
        hint: 'Settings → Store. Shown on receipts and the storefront.',
      },
      {
        key: 'receipt',
        label: 'Receipt header/footer customized',
        done:
          (settings.receiptHeader ?? SEEDED_RECEIPT_HEADER) !== SEEDED_RECEIPT_HEADER ||
          (settings.receiptFooter ?? SEEDED_RECEIPT_FOOTER) !== SEEDED_RECEIPT_FOOTER,
        required: false,
        audience: 'both',
        hint: 'Settings → Receipt.',
      },
      {
        key: 'staff',
        label: 'Staff accounts beyond the owner',
        done: staff.length > 1,
        required: false,
        audience: 'both',
        hint: 'Users → Add user (cashiers, kitchen, drivers).',
      },
      {
        key: 'first_sale',
        label: 'First sale recorded',
        done: !salesSnap.empty,
        required: false,
        audience: 'both',
        hint: 'Ring one up in the POS — the real end-to-end test.',
      },
      {
        key: 'sms_wallet',
        label: 'Messaging wallet funded',
        done:
          walletSnap.exists &&
          ((walletSnap.data() as { balanceCents?: number }).balanceCents ?? 0) > 0,
        required: false,
        audience: 'staff',
        hint: 'Needed only for SMS/WhatsApp receipts and campaigns.',
      },
    ];

    const required = items.filter((i) => i.required);
    const requiredDone = required.filter((i) => i.done).length;
    return {
      tenantId,
      requiredDone,
      requiredTotal: required.length,
      complete: requiredDone === required.length,
      items,
      counts: {
        categories: categories.data().count,
        products: productTotal,
        productsWithoutImage,
      },
    };
  },
};
