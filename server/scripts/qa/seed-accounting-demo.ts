#!/usr/bin/env tsx
/**
 * LOCAL QA ONLY — seeds a demo store into the Firebase EMULATORS (Firestore +
 * Auth) for driving the Accounting module end-to-end in a browser. Refuses to
 * run without both emulator env vars, so it can never touch production.
 *
 *   firebase emulators:start --only firestore,auth --project sheez-app
 *   FIRESTORE_EMULATOR_HOST=127.0.0.1:8181 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 \
 *     npx tsx scripts/qa/seed-accounting-demo.ts
 *
 * Creates: tenant `demo-kitchen` with the finance_accounting feature ON, an
 * OWNER (owner@demo.test / Passw0rd!) and a second approver, products, an open
 * till session with a day of mixed sales (cash, MoMo, card, split, discount),
 * one void, a till closed GHS 10 short, and two expenses. The books themselves
 * are NOT set up — that is the first thing the browser walkthrough does.
 */
import { FieldValue } from 'firebase-admin/firestore';
import { getAuth } from 'firebase-admin/auth';
import { getApps } from 'firebase-admin/app';
import { appDb } from '../../src/lib/firestore.js';
import { tenantStorage } from '../../src/lib/tenant-context.js';
import { posService } from '../../src/services/pos.service.js';
import { salesService } from '../../src/services/sales.service.js';
import { financeTransactionService } from '../../src/services/finance-transaction.service.js';
import { financeCategoryService } from '../../src/services/finance-category.service.js';
import { PaymentMethod, TransactionType, ExpenseCategory, UserRole } from '../../src/constants/enums.js';

const T = 'demo-kitchen';
const FEATURE = 'feat-finance-accounting';

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST) {
    console.error('Refusing to run: both FIRESTORE_EMULATOR_HOST and FIREBASE_AUTH_EMULATOR_HOST must be set.');
    process.exit(1);
  }
  const db = appDb();
  const auth = getAuth(getApps()[0]);

  const users = [
    { email: 'owner@demo.test', name: 'Ama Mensah', role: UserRole.OWNER },
    { email: 'accountant@demo.test', name: 'Kofi Boateng', role: UserRole.OWNER },
  ];
  const uids: string[] = [];
  for (const u of users) {
    let rec;
    try {
      rec = await auth.getUserByEmail(u.email);
    } catch {
      rec = await auth.createUser({ email: u.email, password: 'Passw0rd!', displayName: u.name });
    }
    await auth.setCustomUserClaims(rec.uid, { tenantId: T, tenantSlug: T, role: u.role });
    uids.push(rec.uid);
    await db.collection('tenants').doc(T).collection('users').doc(rec.uid).set({
      name: u.name, email: u.email, emailLower: u.email, role: u.role, isActive: true,
      branchIds: [], allBranches: true, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
    });
    await db.collection('tenant_email_lookups').doc(`${u.email}__${T}`).set({
      emailLower: u.email, tenantId: T, isActive: true,
    });
  }

  await db.collection('tenants').doc(T).set({
    name: 'Demo Kitchen', slug: T, status: 'ACTIVE', createdAt: FieldValue.serverTimestamp(),
  });
  await db.collection('platform_features').doc(FEATURE).set({
    key: 'finance_accounting', name: 'Finance accounting (ledger)', group: 'FINANCE', isDefault: false, sortOrder: 75,
  });
  await db.collection('tenant_features').doc(`${T}__${FEATURE}`).set({
    tenantId: T, platformFeatureId: FEATURE, enabled: true, enabledBy: 'QA',
  });

  await tenantStorage.run({ tenantId: T, tenantSlug: T, branchId: 'main' }, async () => {
    const root = db.collection('tenants').doc(T);
    await root.collection('settings').doc('store').set({
      storeName: 'Demo Kitchen', taxEnabled: true, taxRate: 15, modifiersEnabled: false, currency: 'GHS',
      stockTrackingEnabled: true, financeModuleEnabled: true,
      createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
    });
    await root.collection('categories').doc('c-food').set({ name: 'Food', isActive: true, sortOrder: 1, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    await root.collection('categories').doc('c-drinks').set({ name: 'Drinks', isActive: true, sortOrder: 2, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    const products: Array<[string, string, number, string]> = [
      ['p-jollof', 'Jollof rice with chicken', 4500, 'c-food'],
      ['p-waakye', 'Waakye special', 3500, 'c-food'],
      ['p-sobolo', 'Sobolo', 1000, 'c-drinks'],
    ];
    for (const [id, name, cents, cat] of products) {
      await root.collection('products').doc(id).set({
        name, sku: id, isActive: true, sellingPriceCents: cents, costPriceCents: Math.round(cents * 0.4),
        quantity: 500, minStock: 5, trackStock: true, categoryId: cat, categoryName: cat === 'c-food' ? 'Food' : 'Drinks',
        createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
      });
    }

    const owner = uids[0];
    const session = await posService.openSession({ openingCash: 200, userId: owner });
    const sale = (input: Partial<Parameters<typeof posService.createSale>[0]>) =>
      posService.createSale({ userId: owner, sessionId: session.id, ...input } as any);
    const items = [{ productId: 'p-jollof', quantity: 2 }, { productId: 'p-sobolo', quantity: 2 }];
    // subtotal 110.00, tax 16.50 → 126.50
    await sale({ items, payments: [{ paymentMethod: PaymentMethod.CASH, amount: 130, amountTendered: 130 }] as any });
    await sale({ items, paymentMethod: PaymentMethod.MOBILE_MONEY, amountPaid: 126.5 });
    await sale({ items, paymentMethod: PaymentMethod.CARD, amountPaid: 126.5 });
    await sale({ items: [{ productId: 'p-waakye', quantity: 1 }], discount: 5, discountType: 'FIXED', paymentMethod: PaymentMethod.CASH, amountPaid: 34.5 });
    await sale({
      items,
      payments: [
        { paymentMethod: PaymentMethod.MOBILE_MONEY, amount: 60 },
        { paymentMethod: PaymentMethod.CASH, amount: 66.5 },
      ] as any,
    });
    const voidMe = await sale({ items: [{ productId: 'p-waakye', quantity: 2 }], paymentMethod: PaymentMethod.CASH, amountPaid: 80.5 });
    await salesService.void((voidMe as any).id, owner, 'Customer changed order');
    // Expected cash = 200 + 126.50 + 34.50 + 66.50 = 427.50; count 417.50 (GHS 10 short).
    await posService.closeSession({ sessionId: session.id, closingCash: 417.5, userId: owner });

    const cats = await financeCategoryService.list();
    const find = (n: string) => cats.find((c) => c.name === n);
    const elec = find('Electricity') ?? (await financeCategoryService.create({ name: 'Electricity', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.UTILITIES_ELECTRIC }) as any);
    const gas = find('Cooking gas') ?? (await financeCategoryService.create({ name: 'Cooking gas', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.UTILITIES_GAS }) as any);
    await financeTransactionService.create({ type: TransactionType.EXPENSE, categoryId: elec.id, amount: 150, description: 'ECG prepaid units', paymentMethod: PaymentMethod.MOBILE_MONEY, isPaid: true, userId: owner });
    await financeTransactionService.create({ type: TransactionType.EXPENSE, categoryId: gas.id, amount: 220, description: 'LPG refill (on credit)', paymentMethod: PaymentMethod.CASH, isPaid: false, userId: owner });
  });
  console.log('Seeded demo-kitchen. Sign in as owner@demo.test / Passw0rd!');
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
