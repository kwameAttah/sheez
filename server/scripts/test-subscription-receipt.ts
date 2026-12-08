#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test for the subscription-receipt send path.
 *
 * THE CONTRACT: a paid subscription emails ONE receipt — to the customer and a
 * copy to the admin inbox — exactly once. The trigger already fires only for the
 * caller that applied the renewal; this pins the second guard (`receiptSentAt`)
 * and the "skip when the platform sender isn't configured" / "no recipients"
 * behaviour, plus that the PDF actually renders.
 *
 * Refuses to run unless FIRESTORE_EMULATOR_HOST is set. Run via:
 *   cd server && ENCRYPTION_KEY=emulator-test-key firebase emulators:exec \
 *     --only firestore --project sheez-app 'npx tsx scripts/test-subscription-receipt.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { platformConfigService, type ReceiptConfig } from '../src/services/super-admin/platform-config.service.js';
import { resendService } from '../src/services/resend.service.js';
import { subscriptionReceiptService } from '../src/services/subscription-receipt.service.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); }
  else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}

// ── Stubs — no network. ─────────────────────────────────────────────────────
const SENT: Array<{ to: string | string[]; subject: string; hasPdf: boolean }> = [];
resendService.sendEmail = async (input: any) => {
  SENT.push({
    to: input.to,
    subject: input.subject,
    hasPdf: Array.isArray(input.attachments) && input.attachments.some((a: any) => a.filename?.endsWith('.pdf')),
  });
  return { success: true, messageId: `stub-${SENT.length}` };
};

const CONFIGURED: ReceiptConfig = {
  resendApiKey: 're_test_key',
  fromEmail: 'receipts@sheez-app.web.app',
  fromName: 'Sheez',
  adminEmail: 'admin@sheez-app.web.app',
  logoUrl: null, // null → text fallback, no network fetch
  businessName: 'Sheez',
  headerNote: 'Official subscription receipt',
  footerNote: 'Thank you for choosing Sheez.',
  showLogo: true, showStoreName: true, showPlan: true,
  showPeriod: true, showReference: true, showFooter: true,
};
let RECEIPT_CFG: ReceiptConfig = { ...CONFIGURED };
platformConfigService.getReceiptConfigForSend = async () => RECEIPT_CFG;

const T1 = 'receipt-test-tenant';

async function seedTenantAndPayment(email: string | null): Promise<string> {
  await appDb().collection('tenants').doc(T1).set({ slug: 'receipt-test', name: 'Receipt Test Store' });
  const ref = appDb().collection('billing_payments').doc();
  await ref.set({
    tenantId: T1, subscriptionId: null, provider: 'PAYSTACK',
    reference: `sub-renew-${ref.id}`, amountCents: 150000, currency: 'GHS',
    billingCycle: 'MONTHLY', termMonths: 6, status: 'SUCCESS',
    description: 'Subscription renewal — 6 months', isTest: true,
    userId: 'u1', email,
    periodStart: Timestamp.fromMillis(Date.UTC(2026, 6, 17)),
    periodEnd: Timestamp.fromMillis(Date.UTC(2027, 0, 17)),
    createdAt: Timestamp.now(), paidAt: Timestamp.now(), receiptSentAt: null,
  });
  return ref.id;
}

async function cleanup() {
  const snap = await appDb().collection('billing_payments').where('tenantId', '==', T1).get();
  for (const d of snap.docs) await d.ref.delete();
  await appDb().collection('tenants').doc(T1).delete();
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('REFUSING TO RUN: FIRESTORE_EMULATOR_HOST is not set.');
    process.exit(1);
  }

  console.log('\nA. Renders + sends to customer AND admin copy, once');
  {
    SENT.length = 0;
    RECEIPT_CFG = { ...CONFIGURED };
    const id = await seedTenantAndPayment('owner@store.com');
    const r1 = await subscriptionReceiptService.sendReceipt(id);
    check('first send reports sent', r1.sent === true);
    check('two emails sent (customer + admin copy)', SENT.length === 2, `got ${SENT.length}`);
    check('customer email is the payer', JSON.stringify(SENT[0].to) === JSON.stringify(['owner@store.com']));
    check('admin copy goes to admin inbox', SENT[1].to === 'admin@sheez-app.web.app');
    check('both carry a PDF attachment', SENT.every((s) => s.hasPdf));
    check('admin subject is marked [Copy]', SENT[1].subject.startsWith('[Copy]'));

    const doc = await appDb().collection('billing_payments').doc(id).get();
    check('receiptSentAt stamped', !!(doc.data() as any).receiptSentAt);

    // Second call must be a no-op (idempotency guard).
    SENT.length = 0;
    const r2 = await subscriptionReceiptService.sendReceipt(id);
    check('second send is a no-op', r2.sent === false && r2.reason === 'already sent');
    check('no extra emails on re-send', SENT.length === 0);
    await cleanup();
  }

  console.log('\nB. Skips cleanly when the platform sender is not configured');
  {
    SENT.length = 0;
    RECEIPT_CFG = { ...CONFIGURED, resendApiKey: null };
    const id = await seedTenantAndPayment('owner@store.com');
    const r = await subscriptionReceiptService.sendReceipt(id);
    check('skips with reason', r.sent === false && r.reason === 'sender not configured');
    check('no email attempted', SENT.length === 0);
    const doc = await appDb().collection('billing_payments').doc(id).get();
    check('receiptSentAt NOT stamped (so a later retry can send)', !(doc.data() as any).receiptSentAt);
    await cleanup();
  }

  console.log('\nC. No customer email → still sends the admin copy');
  {
    SENT.length = 0;
    RECEIPT_CFG = { ...CONFIGURED };
    const id = await seedTenantAndPayment(null);
    const r = await subscriptionReceiptService.sendReceipt(id);
    check('admin copy still sent', r.sent === true && SENT.length === 1);
    check('recipient is the admin', SENT[0].to === 'admin@sheez-app.web.app');
    await cleanup();
  }

  console.log('\nD. sendTestReceipt renders a sample and returns ok');
  {
    SENT.length = 0;
    RECEIPT_CFG = { ...CONFIGURED };
    const r = await subscriptionReceiptService.sendTestReceipt('preview@sheez-app.web.app');
    check('test send ok', r.ok === true);
    check('one sample email with a PDF', SENT.length === 1 && SENT[0].hasPdf);
  }

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => { console.error('Crashed:', err); process.exit(1); });
