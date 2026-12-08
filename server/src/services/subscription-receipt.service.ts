import axios from 'axios';
import PDFDocument from 'pdfkit';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { fromCents } from '../lib/money.js';
import { platformConfigService, type ReceiptConfig } from './super-admin/platform-config.service.js';
import { resendService } from './resend.service.js';

/**
 * Emails a branded PDF receipt after a successful subscription payment: one to
 * the paying customer and a copy to the configured hirobase admin inbox. The
 * template (logo, business name, header/footer notes, which fields show) and
 * the platform email sender are configured globally in
 * platform_config/singleton.receiptConfig (SYSTEM_ADMIN, System console →
 * Receipt). Colours are fixed to the hirobase brand.
 *
 * Fired once per payment from subscription.service.verifyRenewal (only the
 * caller that actually applied the renewal reaches the trigger), and guarded a
 * second time by a `receiptSentAt` stamp on the payment doc.
 */

// ── hirobase brand palette (fixed — the admin controls content, not colour) ──
const COLORS = {
  ink: '#262626', // charcoal — body text & the wordmark
  muted: '#6D6D6D', // charcoal500 — labels
  accent: '#E04818', // brand500 terracotta — rules, total
  paid: '#186838', // sage500 — PAID badge
  hair: '#E7E7E7', // charcoal100 — table borders
  cream: '#FDF9F3', // cream100 — table header fill
  white: '#FFFFFF',
};

interface PaymentSlice {
  tenantId: string;
  branchId?: string;
  billingMode?: 'CENTRAL' | 'PER_BRANCH';
  reference: string;
  amountCents: number;
  currency: string;
  termMonths?: number;
  billingCycle: 'MONTHLY' | 'ANNUAL';
  status?: 'PENDING' | 'SUCCESS' | 'FAILED';
  isTest: boolean;
  email?: string | null;
  subscriptionId?: string | null;
  periodStart?: Timestamp | null;
  periodEnd?: Timestamp | null;
  paidAt?: Timestamp | null;
  receiptSentAt?: Timestamp | null;
}

export interface ReceiptData {
  businessName: string;
  logoBuffer: Buffer | null;
  storeName: string | null;
  customerEmail: string | null;
  amount: number; // in the currency's major unit
  currency: string;
  months: number;
  planName: string | null;
  periodStart: Date | null;
  periodEnd: Date | null;
  reference: string;
  receiptNumber: string;
  paidAt: Date;
  isTest: boolean;
  headerNote: string | null;
  footerNote: string | null;
  show: Pick<
    ReceiptConfig,
    'showLogo' | 'showStoreName' | 'showPlan' | 'showPeriod' | 'showReference' | 'showFooter'
  >;
}

const MONTHS = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

function fmtDate(d: Date | null): string {
  if (!d) return '—';
  return `${d.getUTCDate()} ${MONTHS[d.getUTCMonth()]} ${d.getUTCFullYear()}`;
}

/**
 * "GHS 1,500.00" — currency CODE, not the ₵ symbol, because pdfkit's built-in
 * Helvetica can't encode U+20B5 (₵) and would throw. The code reads cleanly on a
 * formal receipt and is safe in both the PDF and the HTML.
 */
function money(amount: number, currency: string): string {
  const s = amount.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  return `${currency || 'GHS'} ${s}`;
}

const monthsLabel = (n: number) => `${n} month${n === 1 ? '' : 's'}`;

/** Receipt number derived from the payment reference (sub-renew-<ts>-<hex>). */
export function receiptNumberFrom(reference: string): string {
  const hex = reference.split('-').pop() || reference;
  return `RCPT-${hex.toUpperCase()}`;
}

async function fetchLogo(url: string | null): Promise<Buffer | null> {
  if (!url) return null;
  try {
    const res = await axios.get<ArrayBuffer>(url, {
      responseType: 'arraybuffer',
      timeout: 8000,
      maxContentLength: 5 * 1024 * 1024,
    });
    return Buffer.from(res.data);
  } catch {
    return null; // logo is best-effort — fall back to the business name
  }
}

// ── PDF rendering ────────────────────────────────────────────────────────────

export function renderReceiptPdf(data: ReceiptData): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    try {
      const doc = new PDFDocument({ size: 'A4', margin: 50 });
      const chunks: Buffer[] = [];
      doc.on('data', (c: Buffer) => chunks.push(c));
      doc.on('end', () => resolve(Buffer.concat(chunks)));
      doc.on('error', reject);

      const left = 50;
      const right = 545; // A4 width 595 − 50 margin
      const contentW = right - left;

      // ── Header: logo/business name (left) + RECEIPT block (right) ──
      let headerBottom = 50;
      if (data.show.showLogo && data.logoBuffer) {
        try {
          doc.image(data.logoBuffer, left, 50, { fit: [170, 54] });
          headerBottom = 50 + 54;
        } catch {
          doc.font('Helvetica-Bold').fontSize(22).fillColor(COLORS.ink).text(data.businessName, left, 52);
          headerBottom = 52 + 26;
        }
      } else {
        doc.font('Helvetica-Bold').fontSize(22).fillColor(COLORS.ink).text(data.businessName, left, 52);
        headerBottom = 52 + 26;
      }

      // Header note (a tagline) sits just under the logo / business name.
      if (data.headerNote) {
        doc.font('Helvetica').fontSize(9).fillColor(COLORS.muted)
          .text(data.headerNote, left, headerBottom + 4, { width: contentW * 0.55 });
        headerBottom = doc.y;
      }

      doc.font('Helvetica-Bold').fontSize(20).fillColor(COLORS.accent)
        .text('RECEIPT', left, 52, { width: contentW, align: 'right' });
      doc.font('Helvetica').fontSize(10).fillColor(COLORS.muted)
        .text(data.receiptNumber, left, 78, { width: contentW, align: 'right' })
        .text(fmtDate(data.paidAt), left, 92, { width: contentW, align: 'right' });

      let y = Math.max(headerBottom, 108) + 16;

      // Accent rule.
      doc.moveTo(left, y).lineTo(right, y).lineWidth(2).strokeColor(COLORS.accent).stroke();
      y += 22;

      // ── Billed-to (left) + Payment (right) ──
      const colGap = 20;
      const colW = (contentW - colGap) / 2;
      const rightX = left + colW + colGap;
      const topY = y;

      doc.font('Helvetica-Bold').fontSize(9).fillColor(COLORS.muted).text('BILLED TO', left, y);
      let ly = y + 14;
      if (data.show.showStoreName && data.storeName) {
        doc.font('Helvetica-Bold').fontSize(12).fillColor(COLORS.ink).text(data.storeName, left, ly, { width: colW });
        ly = doc.y + 2;
      }
      if (data.customerEmail) {
        doc.font('Helvetica').fontSize(10).fillColor(COLORS.muted).text(data.customerEmail, left, ly, { width: colW });
        ly = doc.y;
      }

      doc.font('Helvetica-Bold').fontSize(9).fillColor(COLORS.muted).text('PAYMENT', rightX, topY);
      doc.font('Helvetica').fontSize(10).fillColor(COLORS.ink).text('Paystack', rightX, topY + 14, { width: colW });
      // PAID badge.
      const badgeY = topY + 30;
      const badgeW = 52;
      const badgeH = 18;
      doc.roundedRect(rightX, badgeY, badgeW, badgeH, 4).fill(COLORS.paid);
      doc.font('Helvetica-Bold').fontSize(9).fillColor(COLORS.white)
        .text('PAID', rightX, badgeY + 5, { width: badgeW, align: 'center' });
      if (data.isTest) {
        doc.font('Helvetica-Bold').fontSize(9).fillColor(COLORS.accent)
          .text('TEST MODE', rightX + badgeW + 8, badgeY + 5);
      }

      y = Math.max(ly, badgeY + badgeH) + 24;

      // ── Line-item table ──
      const descX = left + 12;
      const amtColW = 130;
      const amtX = right - amtColW;
      const rowH = 30;

      // Header row.
      doc.rect(left, y, contentW, 22).fill(COLORS.cream);
      doc.font('Helvetica-Bold').fontSize(9).fillColor(COLORS.muted)
        .text('DESCRIPTION', descX, y + 7)
        .text('AMOUNT', amtX, y + 7, { width: amtColW - 12, align: 'right' });
      y += 22;

      // Item row.
      const descParts = ['Subscription renewal'];
      if (data.show.showPlan && data.planName) descParts.push(data.planName);
      const desc = descParts.join(' · ');
      doc.font('Helvetica-Bold').fontSize(11).fillColor(COLORS.ink).text(desc, descX, y + 8, { width: amtX - descX - 12 });
      doc.font('Helvetica').fontSize(9).fillColor(COLORS.muted).text(monthsLabel(data.months), descX, y + 8 + 15);
      doc.font('Helvetica').fontSize(11).fillColor(COLORS.ink)
        .text(money(data.amount, data.currency), amtX, y + 8, { width: amtColW - 12, align: 'right' });
      y += rowH + 8;
      doc.moveTo(left, y).lineTo(right, y).lineWidth(0.5).strokeColor(COLORS.hair).stroke();
      y += 14;

      // Optional meta rows.
      const meta = (label: string, value: string) => {
        doc.font('Helvetica').fontSize(9.5).fillColor(COLORS.muted).text(label, descX, y);
        doc.font('Helvetica').fontSize(9.5).fillColor(COLORS.ink)
          .text(value, amtX - 120, y, { width: amtColW + 108, align: 'right' });
        y += 16;
      };
      if (data.show.showPeriod && (data.periodStart || data.periodEnd)) {
        meta('Covers', `${fmtDate(data.periodStart)} — ${fmtDate(data.periodEnd)}`);
      }
      if (data.show.showReference) {
        meta('Reference', data.reference);
      }

      y += 8;

      // ── Total box (right) ──
      const totalW = 220;
      const totalX = right - totalW;
      const totalH = 46;
      doc.roundedRect(totalX, y, totalW, totalH, 6).fill(COLORS.cream);
      doc.font('Helvetica-Bold').fontSize(9).fillColor(COLORS.muted).text('TOTAL PAID', totalX + 14, y + 10);
      doc.font('Helvetica-Bold').fontSize(18).fillColor(COLORS.accent)
        .text(money(data.amount, data.currency), totalX + 14, y + 22, { width: totalW - 28, align: 'right' });
      y += totalH + 30;

      // ── Footer ──
      if (data.show.showFooter) {
        doc.moveTo(left, y).lineTo(right, y).lineWidth(0.5).strokeColor(COLORS.hair).stroke();
        y += 14;
        const footer = data.footerNote || `Thank you for subscribing to ${data.businessName}.`;
        doc.font('Helvetica').fontSize(10).fillColor(COLORS.muted).text(footer, left, y, { width: contentW, align: 'center' });
      }

      doc.end();
    } catch (err) {
      reject(err);
    }
  });
}

// ── Data assembly + send ─────────────────────────────────────────────────────

function payments() {
  return appDb().collection('billing_payments');
}
function tenants() {
  return appDb().collection('tenants');
}
function subscriptions() {
  return appDb().collection('platform_subscriptions');
}
function plans() {
  return appDb().collection('platform_plans');
}

async function buildReceiptData(
  payment: PaymentSlice,
  cfg: ReceiptConfig,
  logoBuffer: Buffer | null,
): Promise<ReceiptData> {
  const [tenantSnap, planName] = await Promise.all([
    tenants().doc(payment.tenantId).get(),
    (async () => {
      if (!cfg.showPlan || !payment.subscriptionId) return null;
      const sub = await subscriptions().doc(payment.subscriptionId).get();
      const planId = sub.exists ? (sub.data() as { planId?: string }).planId : null;
      if (!planId) return null;
      const plan = await plans().doc(planId).get();
      return plan.exists ? ((plan.data() as { name?: string }).name ?? null) : null;
    })(),
  ]);
  let storeName = tenantSnap.exists ? ((tenantSnap.data() as { name?: string }).name ?? null) : null;
  // When the store bills per branch, name the branch on the receipt.
  if (payment.billingMode === 'PER_BRANCH' && payment.branchId && payment.branchId !== 'main') {
    const branchSnap = await tenants()
      .doc(payment.tenantId)
      .collection('branches')
      .doc(payment.branchId)
      .get();
    const branchName = branchSnap.exists ? ((branchSnap.data() as { name?: string }).name ?? null) : null;
    if (branchName) storeName = storeName ? `${storeName} — ${branchName}` : branchName;
  }
  const months = typeof payment.termMonths === 'number' && payment.termMonths >= 1
    ? payment.termMonths
    : payment.billingCycle === 'ANNUAL' ? 12 : 1;

  return {
    businessName: cfg.businessName,
    logoBuffer,
    storeName,
    customerEmail: payment.email ?? null,
    amount: fromCents(payment.amountCents),
    currency: payment.currency || 'GHS',
    months,
    planName,
    periodStart: payment.periodStart ? payment.periodStart.toDate() : null,
    periodEnd: payment.periodEnd ? payment.periodEnd.toDate() : null,
    reference: payment.reference,
    receiptNumber: receiptNumberFrom(payment.reference),
    paidAt: payment.paidAt ? payment.paidAt.toDate() : new Date(),
    isTest: payment.isTest === true,
    headerNote: cfg.headerNote,
    footerNote: cfg.footerNote,
    show: {
      showLogo: cfg.showLogo,
      showStoreName: cfg.showStoreName,
      showPlan: cfg.showPlan,
      showPeriod: cfg.showPeriod,
      showReference: cfg.showReference,
      showFooter: cfg.showFooter,
    },
  };
}

/** "Name <email>" form Resend requires. */
function fromAddress(cfg: ReceiptConfig): string {
  return cfg.fromName ? `${cfg.fromName} <${cfg.fromEmail}>` : (cfg.fromEmail as string);
}

function emailHtml(data: ReceiptData): string {
  const total = money(data.amount, data.currency);
  return `<div style="font-family:Arial,Helvetica,sans-serif;color:#262626;max-width:520px;margin:0 auto">
    <h2 style="color:#262626;margin:0 0 4px">Payment received</h2>
    <p style="color:#6D6D6D;margin:0 0 16px">Your subscription${
      data.storeName ? ` for <strong>${escapeHtml(data.storeName)}</strong>` : ''
    } has been renewed for ${monthsLabel(data.months)}.</p>
    <table style="border-collapse:collapse;width:100%;margin:0 0 16px">
      <tr><td style="padding:6px 0;color:#6D6D6D">Amount paid</td>
          <td style="padding:6px 0;text-align:right;font-weight:bold;color:#E04818">${total}</td></tr>
      ${
        data.show.showPeriod && (data.periodStart || data.periodEnd)
          ? `<tr><td style="padding:6px 0;color:#6D6D6D">Covers</td><td style="padding:6px 0;text-align:right">${fmtDate(
              data.periodStart,
            )} — ${fmtDate(data.periodEnd)}</td></tr>`
          : ''
      }
      <tr><td style="padding:6px 0;color:#6D6D6D">Receipt</td>
          <td style="padding:6px 0;text-align:right">${data.receiptNumber}</td></tr>
    </table>
    <p style="color:#6D6D6D;font-size:13px;margin:0">Your PDF receipt is attached.${
      data.isTest ? ' <strong style="color:#E04818">(TEST MODE — no real money moved.)</strong>' : ''
    }</p>
    <p style="color:#9b9b9b;font-size:12px;margin:16px 0 0">${escapeHtml(
      data.footerNote || `Thank you for subscribing to ${data.businessName}.`,
    )}</p>
  </div>`;
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c] as string,
  );
}

export const subscriptionReceiptService = {
  renderReceiptPdf,

  /**
   * Send the receipt for a paid subscription. Idempotent via `receiptSentAt`.
   * Best-effort: returns a status object; the caller ignores failures so a
   * receipt problem never affects the payment itself.
   */
  async sendReceipt(paymentId: string): Promise<{ sent: boolean; reason?: string }> {
    const ref = payments().doc(paymentId);
    const snap = await ref.get();
    if (!snap.exists) return { sent: false, reason: 'payment not found' };
    const payment = snap.data() as PaymentSlice;
    if (payment.receiptSentAt) return { sent: false, reason: 'already sent' };

    const cfg = await platformConfigService.getReceiptConfigForSend();
    if (!cfg.resendApiKey || !cfg.fromEmail) {
      console.warn('Subscription receipt: platform email sender not configured — skipping.');
      return { sent: false, reason: 'sender not configured' };
    }

    const recipients: string[] = [];
    if (payment.email) recipients.push(payment.email);
    // The admin copy always goes out (hirobase's record), even if the customer
    // email is missing.
    const adminCopy = cfg.adminEmail && cfg.adminEmail !== payment.email ? cfg.adminEmail : null;
    if (recipients.length === 0 && !adminCopy) {
      return { sent: false, reason: 'no recipients' };
    }

    const logoBuffer = cfg.showLogo ? await fetchLogo(cfg.logoUrl) : null;
    const data = await buildReceiptData(payment, cfg, logoBuffer);
    const pdf = await renderReceiptPdf(data);
    const attachment = {
      filename: `${data.receiptNumber}.pdf`,
      content: pdf,
      contentType: 'application/pdf',
    };
    const from = fromAddress(cfg);
    const subjectBase = `Subscription receipt — ${money(data.amount, data.currency)}`;

    let anySent = false;
    if (recipients.length > 0) {
      const r = await resendService.sendEmail({
        apiKey: cfg.resendApiKey,
        from,
        to: recipients,
        subject: subjectBase,
        html: emailHtml(data),
        attachments: [attachment],
      });
      anySent = anySent || r.success;
      if (!r.success) console.error('Subscription receipt (customer) failed:', r.errorMessage);
    }
    if (adminCopy) {
      const r = await resendService.sendEmail({
        apiKey: cfg.resendApiKey,
        from,
        to: adminCopy,
        subject: `[Copy] ${subjectBase}${data.storeName ? ` — ${data.storeName}` : ''}`,
        html: emailHtml(data),
        attachments: [attachment],
      });
      anySent = anySent || r.success;
      if (!r.success) console.error('Subscription receipt (admin copy) failed:', r.errorMessage);
    }

    // Stamp only when at least one email actually went out, so a transient
    // provider outage lets a later retry (e.g. the webhook path) try again.
    if (anySent) {
      await ref.update({ receiptSentAt: FieldValue.serverTimestamp() });
    }
    return anySent ? { sent: true } : { sent: false, reason: 'provider rejected' };
  },

  /**
   * Build the receipt PDF for a paid subscription and hand it back as bytes —
   * the download behind Console → Subscription → Payments.
   *
   * Deliberately NOT `sendReceipt` with the email removed. That path needs a
   * configured Resend sender AND a recipient, and stamps `receiptSentAt` when
   * it gets through. A download needs none of that — it is the only way to
   * obtain a receipt at all while the platform sender is unconfigured — and it
   * must not stamp `receiptSentAt`, because nothing was sent to anyone.
   *
   * A receipt is proof that money arrived, so an unpaid row is REFUSED rather
   * than rendered: a PDF stamped PAID for a PENDING payment is a document a
   * store could later hold us to.
   */
  async buildReceiptForPayment(
    paymentId: string,
  ): Promise<{ pdf: Buffer; filename: string; receiptNumber: string }> {
    const snap = await payments().doc(paymentId).get();
    if (!snap.exists) throw new AppError(404, 'Payment not found');
    const payment = snap.data() as PaymentSlice;
    const status = payment.status ?? 'PENDING';
    if (status !== 'SUCCESS') {
      throw new AppError(
        400,
        status === 'PENDING'
          ? 'This payment has not been paid yet, so it has no receipt. Check it with ' +
            'Paystack (or record the offline payment) first.'
          : 'This payment failed, so it has no receipt.',
      );
    }

    // The masked config: rendering needs the template (logo, business name,
    // notes, field toggles) and never the Resend key.
    const cfg = await platformConfigService.getReceiptConfig();
    const logoBuffer = cfg.showLogo ? await fetchLogo(cfg.logoUrl) : null;
    const data = await buildReceiptData(payment, cfg, logoBuffer);
    const pdf = await renderReceiptPdf(data);
    return { pdf, filename: `${data.receiptNumber}.pdf`, receiptNumber: data.receiptNumber };
  },

  /**
   * Send a SAMPLE receipt to `toEmail` so the admin can preview the template
   * from the System console. Uses the live config (logo, notes, toggles) with
   * placeholder payment data. Does not touch any real payment.
   */
  async sendTestReceipt(toEmail: string): Promise<{ ok: boolean; message: string }> {
    const cfg = await platformConfigService.getReceiptConfigForSend();
    if (!cfg.resendApiKey || !cfg.fromEmail) {
      return { ok: false, message: 'Set the Resend API key and From address first.' };
    }
    const now = new Date();
    const end = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() + 6, now.getUTCDate()));
    const logoBuffer = cfg.showLogo ? await fetchLogo(cfg.logoUrl) : null;
    const data: ReceiptData = {
      businessName: cfg.businessName,
      logoBuffer,
      storeName: 'Sample Store',
      customerEmail: toEmail,
      amount: 1500,
      currency: 'GHS',
      months: 6,
      planName: 'Standard',
      periodStart: now,
      periodEnd: end,
      reference: `sub-renew-${Date.now()}-sample01`,
      receiptNumber: 'RCPT-SAMPLE01',
      paidAt: now,
      isTest: true,
      headerNote: cfg.headerNote,
      footerNote: cfg.footerNote,
      show: {
        showLogo: cfg.showLogo,
        showStoreName: cfg.showStoreName,
        showPlan: cfg.showPlan,
        showPeriod: cfg.showPeriod,
        showReference: cfg.showReference,
        showFooter: cfg.showFooter,
      },
    };
    const pdf = await renderReceiptPdf(data);
    const r = await resendService.sendEmail({
      apiKey: cfg.resendApiKey,
      from: fromAddress(cfg),
      to: toEmail,
      subject: '[Sample] Subscription receipt preview',
      html: emailHtml(data),
      attachments: [{ filename: 'sample-receipt.pdf', content: pdf, contentType: 'application/pdf' }],
    });
    return r.success
      ? { ok: true, message: `Sample receipt sent to ${toEmail}.` }
      : { ok: false, message: r.errorMessage || 'Resend rejected the message.' };
  },
};
