import { Router, type Request } from 'express';
import { z } from 'zod';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { featureGuard } from '../middleware/featureGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { permissionService } from '../services/permission.service.js';
import { ledgerService, ACCOUNTING_FEATURE_KEY } from '../services/accounting/ledger.service.js';
import { ledgerAutoPostService } from '../services/accounting/ledger-autopost.service.js';
import { ledgerMealService } from '../services/accounting/ledger-meal.service.js';
import type { Actor } from '../services/accounting/ledger-posting.js';

/**
 * Finance accounting (Phase 1) — `/api/accounting/*`.
 *
 * EVERY route sits behind `featureGuard('finance_accounting')`: the platform
 * feature is OFF by default, so for every tenant that has not been switched on
 * in the System console this whole surface is a 403 and nothing else changes.
 */
const router = Router();
router.use(authenticate, featureGuard(ACCOUNTING_FEATURE_KEY));

const actorOf = (req: Request): Actor => ({ id: req.user!.id, name: req.user!.name });
const canManage = (req: Request) => permissionService.hasPermission(req.user!.role, 'accounting.manage');

const accountType = z.enum(['ASSET', 'LIABILITY', 'EQUITY', 'REVENUE', 'EXPENSE']);
const cents = z.number().int().min(0);
const codeMap = z.record(z.string(), z.string());

// ── Status & set-up ──

router.get(
  '/status',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.status() });
  }),
);

router.post(
  '/setup',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    const body = z.object({ startDate: z.string() }).parse(req.body);
    res.status(201).json({ success: true, data: await ledgerService.setup(body, actorOf(req)) });
  }),
);

router.get(
  '/settings',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.getSettings() });
  }),
);

router.put(
  '/settings',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        limits: z
          .object({
            journalApprovalThresholdCents: cents.optional(),
            backdateDays: z.number().int().min(0).max(366).optional(),
            tillToleranceCents: cents.optional(),
          })
          .optional(),
        receiptAccounts: codeMap.optional(),
        paymentAccounts: codeMap.optional(),
        categoryAccounts: codeMap.optional(),
        revenueAccounts: codeMap.optional(),
        startDate: z.string().optional(),
        vatRegistered: z.boolean().optional(),
        defaultPurchaseAccount: z.string().optional(),
      })
      .strict()
      .parse(req.body);
    res.json({ success: true, data: await ledgerService.updateSettings(body, actorOf(req)) });
  }),
);

/** "Bring up to date" — run the auto-poster for this store now. */
router.post(
  '/sync',
  requirePermission('accounting.post'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerAutoPostService.syncTenant({ budgetMs: 25_000 }) });
  }),
);

router.get(
  '/exceptions',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.listExceptions() });
  }),
);

// ── Chart of accounts ──

router.get(
  '/accounts',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.listAccounts() });
  }),
);

router.post(
  '/accounts',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        code: z.string(),
        name: z.string().min(1).max(80),
        type: accountType,
        group: z.string().max(60).default('Other'),
        isContra: z.boolean().optional(),
      })
      .parse(req.body);
    res.status(201).json({ success: true, data: await ledgerService.createAccount(body, actorOf(req)) });
  }),
);

router.put(
  '/accounts/:code',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        name: z.string().min(1).max(80).optional(),
        group: z.string().max(60).optional(),
        isActive: z.boolean().optional(),
        type: accountType.optional(),
        isContra: z.boolean().optional(),
      })
      .strict()
      .parse(req.body);
    res.json({ success: true, data: await ledgerService.updateAccount(req.params.code, body, actorOf(req)) });
  }),
);

router.delete(
  '/accounts/:code',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await ledgerService.deleteAccount(req.params.code, actorOf(req)) });
  }),
);

// ── Periods ──

router.get(
  '/periods',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.listPeriods() });
  }),
);

router.post(
  '/periods/:period/:action(close|lock|reopen)',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    const { reason } = z.object({ reason: z.string().max(500).optional() }).parse(req.body ?? {});
    const action = req.params.action as 'close' | 'lock' | 'reopen';
    res.json({ success: true, data: await ledgerService.setPeriodStatus(req.params.period, action, actorOf(req), reason) });
  }),
);

// ── Journals & approvals ──

router.get(
  '/journals',
  requirePermission('accounting.view'),
  asyncHandler(async (req, res) => {
    const q = req.query as Record<string, string | undefined>;
    const result = await ledgerService.listJournals({
      from: q.from,
      to: q.to,
      source: q.source,
      status: q.status,
      q: q.q,
      page: q.page ? parseInt(q.page, 10) : undefined,
      limit: q.limit ? parseInt(q.limit, 10) : undefined,
    });
    res.json({ success: true, ...result });
  }),
);

router.get(
  '/journals/:id',
  requirePermission('accounting.view'),
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await ledgerService.getJournal(req.params.id) });
  }),
);

const lineSchema = z.object({
  accountCode: z.string().min(1),
  debitCents: cents.default(0),
  creditCents: cents.default(0),
  branchId: z.string().nullable().optional(),
  note: z.string().max(200).nullable().optional(),
});

router.post(
  '/journals',
  requirePermission('accounting.post'),
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        date: z.string(),
        memo: z.string().min(1).max(200),
        reason: z.string().min(1).max(500),
        lines: z.array(lineSchema).min(2).max(200),
        attachments: z.array(z.object({ url: z.string().url(), name: z.string().max(120) })).max(8).optional(),
      })
      .parse(req.body);
    const data = await ledgerService.createManualJournal(body, actorOf(req), { canManage: await canManage(req) });
    res.status(201).json({ success: true, data });
  }),
);

router.post(
  '/journals/:id/reverse',
  requirePermission('accounting.post'),
  asyncHandler(async (req, res) => {
    const body = z.object({ date: z.string().optional(), reason: z.string().min(1).max(500) }).parse(req.body);
    const data = await ledgerService.reverseJournal(req.params.id, body, actorOf(req), { canManage: await canManage(req) });
    res.status(201).json({ success: true, data });
  }),
);

router.get(
  '/approvals',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.listApprovals() });
  }),
);

router.post(
  '/journals/:id/approve',
  requirePermission('accounting.approve'),
  asyncHandler(async (req, res) => {
    const data = await ledgerService.approveJournal(req.params.id, actorOf(req), { canManage: await canManage(req) });
    res.json({ success: true, data });
  }),
);

router.post(
  '/journals/:id/reject',
  requirePermission('accounting.approve'),
  asyncHandler(async (req, res) => {
    const { comment } = z.object({ comment: z.string().min(1).max(500) }).parse(req.body);
    res.json({ success: true, data: await ledgerService.rejectJournal(req.params.id, comment, actorOf(req)) });
  }),
);

// ── Stock in the books (perpetual inventory) ──

router.get(
  '/stock',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerService.stockReport() });
  }),
);

router.post(
  '/stock/enable',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await ledgerService.enableStockTracking(actorOf(req)) });
  }),
);

// ── Meal programmes in the books ──

router.get(
  '/meal-programmes',
  requirePermission('accounting.view'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await ledgerMealService.status() });
  }),
);

router.post(
  '/meal-programmes/enable',
  requirePermission('accounting.manage'),
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await ledgerMealService.enable(actorOf(req)) });
  }),
);

// ── Reports ──

router.get(
  '/trial-balance',
  requirePermission('accounting.view'),
  asyncHandler(async (req, res) => {
    const q = req.query as Record<string, string | undefined>;
    const tb = await ledgerService.trialBalance({ from: q.from, to: q.to });
    if (q.format === 'csv') {
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', `attachment; filename="TrialBalance_${tb.from}_${tb.to}.csv"`);
      return res.send(ledgerService.trialBalanceCsv(tb));
    }
    res.json({ success: true, data: tb });
  }),
);

router.get(
  '/ledger',
  requirePermission('accounting.view'),
  asyncHandler(async (req, res) => {
    const q = req.query as Record<string, string | undefined>;
    if (!q.account) return res.status(400).json({ success: false, message: 'account is required' });
    res.json({ success: true, data: await ledgerService.generalLedger({ account: q.account, from: q.from, to: q.to }) });
  }),
);

export default router;

// ── Internal: scheduled sweep (shared secret, outside the tenant chain) ──

export const internalAccountingRouter = Router();

internalAccountingRouter.post(
  '/sweep',
  asyncHandler(async (req, res) => {
    const secret = process.env.LEDGER_SWEEP_SECRET || process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) return res.status(500).json({ success: false, message: 'Ledger sweep not configured' });
    if (req.headers['x-ledger-secret'] !== secret) {
      return res.status(403).json({ success: false, message: 'Forbidden' });
    }
    const summary = await ledgerAutoPostService.sweepAll();
    res.json({ success: true, data: summary });
  }),
);
