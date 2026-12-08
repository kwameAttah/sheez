import { Router, type NextFunction, type Request, type Response } from 'express';
import multer from 'multer';
import * as XLSX from 'xlsx';
import { z } from 'zod';
import { authenticate } from '../middleware/auth.js';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';
import { featureGuard } from '../middleware/featureGuard.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { tenantStorage } from '../lib/tenant-context.js';
import { mapImportHeaders } from '../lib/member-import.js';
import { CHECK_IN_METHODS, FACE_MAX_TEMPLATES, FACE_TEMPLATE_LENGTH } from '../lib/meal-checkin.js';
import {
  MEAL_PROGRAMMES_FEATURE_KEY,
  mealProgrammeService,
  type Actor,
} from '../services/meal-programme.service.js';
import { mealServingService } from '../services/meal-serving.service.js';
import { mealPaymentsService } from '../services/meal-payments.service.js';
import { mealCompanyService } from '../services/meal-company.service.js';
import { mealDashboardService } from '../services/meal-dashboard.service.js';
import { mealCheckInService } from '../services/meal-checkin.service.js';
import { mealAttendanceService } from '../services/meal-attendance.service.js';
import { whatsappInboxService } from '../services/whatsapp-inbox.service.js';
import { permissionService } from '../services/permission.service.js';

/**
 * Meal programmes — `/api/meal-programmes/*` (step 2 of the PRD: the register).
 *
 * EVERY route sits behind `featureGuard('meal_programmes')`: the platform
 * feature is OFF by default, so for a store that has not been switched on in
 * the System console this whole surface is a 403 and nothing else changes.
 *
 * `meal_programmes.view` reads children's names and guardians' numbers;
 * `meal_programmes.manage` changes them. Both are OWNER-only by default.
 */
const router = Router();
router.use(authenticate, featureGuard(MEAL_PROGRAMMES_FEATURE_KEY));

const VIEW = requirePermission('meal_programmes.view');
const MANAGE = requirePermission('meal_programmes.manage');
// The serving screen is used by attendants who must NOT see the whole register
// screens, and read by managers who do not serve: either key opens it.
const VIEW_OR_SERVE = async (req: Request, _res: Response, next: NextFunction) => {
  try {
    const role = req.user!.role;
    const ok =
      (await permissionService.hasPermission(role, 'meal_programmes.serve')) ||
      (await permissionService.hasPermission(role, 'meal_programmes.view'));
    next(ok ? undefined : new AppError(403, 'Insufficient permissions'));
  } catch (e) {
    next(e);
  }
};
const SERVE = requirePermission('meal_programmes.serve');
const actorOf = (req: Request): Actor => ({ id: req.user!.id, name: req.user!.name });
const id = z.string().min(1).max(60).regex(/^[A-Za-z0-9_-]+$/);
const text = (max: number) => z.string().trim().max(max);
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

const institutionBody = z.object({
  name: text(120).optional(),
  type: z.enum(['SCHOOL', 'COMPANY']).optional(),
  site: text(200).optional(),
  contactName: text(120).optional(),
  contactPhone: text(30).optional(),
  contactEmail: text(160).optional(),
  billingName: text(120).optional(),
  billingAddress: text(200).optional(),
  isActive: z.boolean().optional(),
});

const programmeBody = z.object({
  name: text(120).optional(),
  startDate: date.optional(),
  endDate: date.nullable().optional(),
  weekdays: z.array(z.number().int().min(1).max(7)).max(7).optional(),
  slots: z
    .array(
      z.object({
        id: z.string().max(40).optional(),
        name: text(60),
        priceCents: z.number().int().min(0).max(100_000_00).optional(),
        effectiveFrom: date.optional(),
      }),
    )
    .max(6)
    .optional(),
  countBasis: z.enum(['CHECK_IN', 'ORDER']).optional(),
  chargeTrigger: z.enum(['COLLECTED', 'ORDERED_AT_CUTOFF', 'GUARANTEED_MINIMUM']).optional(),
  payer: z.enum(['GUARDIAN', 'INSTITUTION']).optional(),
  allowAdvance: z.boolean().optional(),
  allowArrears: z.boolean().optional(),
  billingInterval: z.enum(['WEEK', 'MONTH', 'TERM']).optional(),
  cutoffTime: z.string().max(5).nullable().optional(),
  cutoffDaysBefore: z.number().int().optional(),
  guaranteedMinimum: z.number().int().optional(),
  dishes: z
    .array(z.object({ id: z.string().max(40).optional(), name: text(80), active: z.boolean().optional() }))
    .max(60)
    .optional(),
  dormantAfterDays: z.number().int().optional(),
});

const guardianBody = z.object({ name: text(120).optional(), phone: text(30), primary: z.boolean().optional() });

const rowBody = z.object({
  row: z.number().int().min(1).max(100000),
  name: z.string().max(200),
  group: z.string().max(100),
  externalId: z.string().max(60).optional(),
  guardianName: z.string().max(200).optional(),
  guardianPhone: z.string().max(40).optional(),
  secondPhone: z.string().max(40).optional(),
});
const rowsBody = z.array(rowBody).min(1).max(5000);

const decisionBody = z.union([
  z.object({ action: z.literal('SKIP') }),
  z.object({ action: z.literal('ADD_NEW') }),
  z.object({ action: z.literal('UPDATE'), memberId: id }),
]);

const listUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 5 * 1024 * 1024, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (/\.(csv|xlsx|xls)$/i.test(file.originalname)) cb(null, true);
    else cb(new Error('Upload a CSV or Excel file (.csv, .xlsx, .xls).'));
  },
});
const uploadErrors = (err: Error, _req: Request, _res: Response, next: NextFunction) => {
  if (!err) return next();
  const tooBig = err instanceof multer.MulterError && err.code === 'LIMIT_FILE_SIZE';
  next(new AppError(400, tooBig ? 'That file is larger than 5MB' : err.message));
};
// multer drops the request's AsyncLocalStorage; put the store context back.
const restoreTenantContext = (req: Request, _res: Response, next: NextFunction) => {
  tenantStorage.run({ tenantId: req.tenantId!, tenantSlug: req.tenantSlug! }, () => next());
};

// ── Schools and companies ──

// Readable with the serve key too: the person at the serving line has to pick
// which programme they are serving, and sees only names here.
router.get(
  '/institutions',
  VIEW_OR_SERVE,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealProgrammeService.listInstitutions() });
  }),
);

router.post(
  '/institutions',
  MANAGE,
  asyncHandler(async (req, res) => {
    const data = await mealProgrammeService.saveInstitution(null, institutionBody.parse(req.body) as any);
    res.status(201).json({ success: true, data });
  }),
);

router.put(
  '/institutions/:id',
  MANAGE,
  asyncHandler(async (req, res) => {
    const data = await mealProgrammeService.saveInstitution(
      id.parse(req.params.id),
      institutionBody.parse(req.body) as any,
    );
    res.json({ success: true, data });
  }),
);

// ── Programmes ──

router.post(
  '/institutions/:id/programmes',
  MANAGE,
  asyncHandler(async (req, res) => {
    const data = await mealProgrammeService.createProgramme(
      id.parse(req.params.id),
      programmeBody.parse(req.body) as any,
    );
    res.status(201).json({ success: true, data });
  }),
);

router.get(
  '/programmes/:id',
  VIEW_OR_SERVE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealProgrammeService.getProgramme(id.parse(req.params.id)) });
  }),
);

router.put(
  '/programmes/:id',
  MANAGE,
  asyncHandler(async (req, res) => {
    const data = await mealProgrammeService.updateProgramme(
      id.parse(req.params.id),
      programmeBody.parse(req.body) as any,
    );
    res.json({ success: true, data });
  }),
);

router.post(
  '/programmes/:id/activate',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealProgrammeService.activate(id.parse(req.params.id), actorOf(req)) });
  }),
);

router.post(
  '/programmes/:id/end',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealProgrammeService.end(id.parse(req.params.id)) });
  }),
);

// A new draft programme from this one. People come across separately (below).
router.post(
  '/programmes/:id/duplicate',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        name: text(120),
        institutionId: id.optional(),
        startDate: date,
        endDate: date.nullable().optional(),
        copy: z
          .object({ days: z.boolean().optional(), meals: z.boolean().optional(), rules: z.boolean().optional(), dishes: z.boolean().optional() })
          .optional(),
      })
      .parse(req.body);
    const data = await mealProgrammeService.duplicateProgramme(id.parse(req.params.id), body as any);
    res.status(201).json({ success: true, data });
  }),
);

// Copy people from another programme (a past term, another site): who would come.
const groupMapBody = z.record(z.string().max(100), z.string().max(100)).optional();
router.post(
  '/programmes/:id/copy-members/preview',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z.object({ fromProgrammeId: id, groupMap: groupMapBody }).parse(req.body);
    res.json({ success: true, data: await mealProgrammeService.previewCopy(id.parse(req.params.id), body as any) });
  }),
);

router.post(
  '/programmes/:id/copy-members',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        fromProgrammeId: id,
        memberIds: z.array(id).min(1).max(5000),
        groupMap: groupMapBody,
        confirmed: z.array(id).max(5000).optional(),
      })
      .parse(req.body);
    const data = await mealProgrammeService.copyMembers(id.parse(req.params.id), body as any, actorOf(req), {
      copyPhoto: (photo, programmeId, memberId) => mealCheckInService.copyPhoto(photo, programmeId, memberId),
    });
    res.json({ success: true, data });
  }),
);

// Who ate and who did not, for a day, a week, a month or any stretch up to a year.
router.get(
  '/programmes/:id/attendance',
  VIEW,
  asyncHandler(async (req, res) => {
    const q = z
      .object({ from: date, to: date, slotId: z.string().max(40).optional(), group: z.string().max(100).optional() })
      .parse(req.query);
    res.json({
      success: true,
      data: await mealAttendanceService.report(id.parse(req.params.id), q as { from: string; to: string; slotId?: string; group?: string }),
    });
  }),
);

// ── Members ──

router.get(
  '/programmes/:id/members',
  VIEW,
  asyncHandler(async (req, res) => {
    const q = z
      .object({
        q: z.string().max(80).optional(),
        group: z.string().max(60).optional(),
        status: z.enum(['ACTIVE', 'INACTIVE']).optional(),
      })
      .parse(req.query);
    res.json({ success: true, data: await mealProgrammeService.listMembers(id.parse(req.params.id), q as any) });
  }),
);

router.post(
  '/programmes/:id/members',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        name: text(120).min(1),
        group: text(60).min(1),
        externalId: text(40).optional(),
        guardianName: text(120).optional(),
        guardianPhone: text(30).optional(),
        secondPhone: text(30).optional(),
        notes: text(500).optional(),
        confirmNotDuplicate: z.boolean().optional(),
      })
      .parse(req.body);
    const data = await mealProgrammeService.addMember(id.parse(req.params.id), body as any, actorOf(req));
    res.status(201).json({ success: true, data });
  }),
);

router.put(
  '/members/:id',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        name: text(120).optional(),
        group: text(60).optional(),
        externalId: text(40).nullable().optional(),
        notes: text(500).optional(),
        guardians: z.array(guardianBody).max(4).optional(),
      })
      .parse(req.body);
    res.json({ success: true, data: await mealProgrammeService.updateMember(id.parse(req.params.id), body as any) });
  }),
);

router.post(
  '/members/:id/status',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z.object({ status: z.enum(['ACTIVE', 'INACTIVE']), reason: text(200).optional() }).parse(req.body);
    const data = await mealProgrammeService.setMemberStatus(
      id.parse(req.params.id),
      body.status as 'ACTIVE' | 'INACTIVE',
      body.reason ?? '',
      actorOf(req),
    );
    res.json({ success: true, data });
  }),
);

// ── List upload: parse → preview → commit. Nothing is saved before commit. ──

router.get(
  '/import/template',
  VIEW,
  asyncHandler(async (req, res) => {
    const company = req.query.type === 'COMPANY';
    const header = company
      ? ['Name', 'Department', 'Staff ID']
      : ['Name', 'Class', 'Student ID', 'Parent name', 'Parent phone', 'Second phone'];
    const sample = company
      ? ['Kofi Mensah', 'Finance', 'E-014']
      : ['Ama Owusu', 'Class 4', 'S-101', 'Abena Owusu', '0241234567', ''];
    const ws = XLSX.utils.aoa_to_sheet([header, sample]);
    const wb = XLSX.utils.book_new();
    XLSX.utils.book_append_sheet(wb, ws, 'Members');
    const buf = XLSX.write(wb, { type: 'buffer', bookType: 'xlsx' });
    res.setHeader('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    res.setHeader('Content-Disposition', 'attachment; filename="member-list-template.xlsx"');
    res.send(buf);
  }),
);

router.post(
  '/import/parse',
  MANAGE,
  listUpload.single('file'),
  uploadErrors,
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) throw new AppError(400, 'No file uploaded');
    let raw: Record<string, unknown>[];
    try {
      // `raw: false` keeps a phone typed as a number from losing its leading 0
      // where the cell was formatted as text, and reads numbers as shown.
      const workbook = XLSX.read(req.file.buffer, { raw: false });
      const sheet = workbook.Sheets[workbook.SheetNames[0]];
      raw = sheet ? XLSX.utils.sheet_to_json(sheet, { raw: false, defval: '' }) : [];
    } catch {
      throw new AppError(400, 'That file could not be read. Save it as .xlsx or .csv and try again.');
    }
    if (raw.length === 0) throw new AppError(400, 'That file has no rows under its heading row');
    if (raw.length > 5000) throw new AppError(400, 'That list is too long. Split it into files of 5,000 rows or fewer.');
    const rows = raw
      .map((r, i) => ({ row: i + 2, ...mapImportHeaders(r) }))
      // A fully blank line in the middle of a sheet is not a member.
      .filter((r) => r.name || r.group || r.externalId || r.guardianPhone);
    if (rows.every((r) => !r.name)) {
      throw new AppError(400, 'No "Name" column was found. Use the template, or name the column "Name".');
    }
    res.json({ success: true, data: { filename: req.file.originalname, rows } });
  }),
);

router.post(
  '/programmes/:id/import/preview',
  MANAGE,
  asyncHandler(async (req, res) => {
    const { rows } = z.object({ rows: rowsBody }).parse(req.body);
    res.json({ success: true, data: await mealProgrammeService.previewImport(id.parse(req.params.id), rows as any) });
  }),
);

router.post(
  '/programmes/:id/import/commit',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        rows: rowsBody,
        decisions: z.record(z.string().regex(/^\d+$/), decisionBody).optional(),
        missing: z.record(id, z.enum(['KEEP', 'INACTIVATE'])).optional(),
        filename: z.string().max(200).optional(),
      })
      .parse(req.body);
    const data = await mealProgrammeService.commitImport(id.parse(req.params.id), body as any, actorOf(req));
    res.json({ success: true, data });
  }),
);

router.get(
  '/programmes/:id/imports',
  VIEW,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealProgrammeService.listImports(id.parse(req.params.id)) });
  }),
);

// ── Serving and balances (step 3) ──

const servingId = z.string().min(1).max(160).regex(/^[A-Za-z0-9_-]+$/);
const serveBody = z.object({
  memberId: id,
  date,
  slotId: z.string().min(1).max(40),
  clientEventId: z.string().min(8).max(80).optional(),
  servedAt: z.string().max(40).optional(),
});

router.get(
  '/programmes/:id/register',
  VIEW_OR_SERVE,
  asyncHandler(async (req, res) => {
    const q = z.object({ date, slotId: z.string().min(1).max(40) }).parse(req.query);
    const data = await mealServingService.register(id.parse(req.params.id), q.date as string, q.slotId as string);
    res.json({ success: true, data });
  }),
);

router.post(
  '/programmes/:id/serve',
  SERVE,
  asyncHandler(async (req, res) => {
    const body = serveBody.parse(req.body);
    const data = await mealServingService.serve({ ...(body as any), programmeId: id.parse(req.params.id) }, actorOf(req));
    res.status(data.duplicate ? 200 : 201).json({ success: true, data });
  }),
);

// Check-ins a device held while offline, sent together. Each gets its own
// answer; one refusal never blocks the rest.
router.post(
  '/programmes/:id/serve/batch',
  SERVE,
  asyncHandler(async (req, res) => {
    const { items } = z
      .object({ items: z.array(serveBody.extend({ clientEventId: z.string().min(8).max(80) })).min(1).max(200) })
      .parse(req.body);
    const data = await mealServingService.serveBatch(id.parse(req.params.id), items as any, actorOf(req));
    res.json({ success: true, data });
  }),
);

// Reversing a meal changes a child's money, so it is a manager's action with a
// reason, not something the person at the queue can do alone.
router.post(
  '/servings/:id/reverse',
  MANAGE,
  asyncHandler(async (req, res) => {
    const { reason } = z.object({ reason: text(200).min(3) }).parse(req.body);
    const data = await mealServingService.reverse(servingId.parse(req.params.id), reason as string, actorOf(req));
    res.json({ success: true, data });
  }),
);

router.post(
  '/members/:id/opening-balance',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        advanceCents: z.number().int().min(0).max(100_000_00),
        arrearsCents: z.number().int().min(0).max(100_000_00),
        reason: text(200).min(3),
      })
      .parse(req.body);
    const data = await mealServingService.setOpeningBalance(id.parse(req.params.id), body as any, actorOf(req));
    res.json({ success: true, data });
  }),
);

// Every parent and the children linked to their number (the Parents page).
router.get(
  '/parents',
  VIEW,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealProgrammeService.parents() });
  }),
);

router.get(
  '/members/:id/statement',
  VIEW,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealServingService.statement(id.parse(req.params.id)) });
  }),
);

router.get(
  '/programmes/:id/dormant',
  VIEW,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealServingService.dormant(id.parse(req.params.id)) });
  }),
);

// ── Payments: claims, verified receipts, statements, transfers, refunds (step 4) ──

const FINANCE = requirePermission('meal_programmes.finance');
const APPROVE = requirePermission('meal_programmes.approve');
const money = z.number().int().min(1).max(100_000_00);
const method = z.enum(['MOBILE_MONEY', 'BANK_TRANSFER', 'CASH', 'CHEQUE', 'OTHER']);
const claimId = z.string().min(1).max(80).regex(/^[A-Za-z0-9_-]+$/);

router.get(
  '/claims',
  FINANCE,
  asyncHandler(async (req, res) => {
    const q = z.object({ status: z.enum(['OPEN', 'DONE']).optional() }).parse(req.query);
    res.json({ success: true, data: await mealPaymentsService.listClaims(q as any) });
  }),
);

// Staff put a WhatsApp message on the claims list by hand (any sender).
router.post(
  '/claims/from-message',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({ chatId: z.string().min(1).max(80).regex(/^[a-z0-9_]+$/), messageId: z.string().min(1).max(200).regex(/^[A-Za-z0-9_.@-]+$/) })
      .parse(req.body);
    const info = await whatsappInboxService.attachmentInfo(body.chatId as string, body.messageId as string);
    const data = await mealPaymentsService.claimFromMessage(info, { auto: false });
    res.status(201).json({ success: true, data });
  }),
);

router.get(
  '/claims/:id',
  FINANCE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealPaymentsService.getClaim(claimId.parse(req.params.id)) });
  }),
);

// The slip itself, for finance staff who may not have inbox access.
router.get(
  '/claims/:id/attachment',
  FINANCE,
  asyncHandler(async (req, res) => {
    const file = await mealPaymentsService.claimAttachment(claimId.parse(req.params.id));
    res.setHeader('Content-Type', file.mimetype);
    res.setHeader('Content-Length', String(file.buffer.length));
    res.setHeader('Content-Disposition', `inline; filename="${file.filename.replace(/"/g, '')}"`);
    res.setHeader('Cache-Control', 'private, no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.send(file.buffer);
  }),
);

router.post(
  '/claims/:id/reject',
  FINANCE,
  asyncHandler(async (req, res) => {
    const { reason } = z.object({ reason: text(200).min(3) }).parse(req.body);
    res.json({ success: true, data: await mealPaymentsService.rejectClaim(claimId.parse(req.params.id), reason as string, actorOf(req)) });
  }),
);

router.get(
  '/household',
  FINANCE,
  asyncHandler(async (req, res) => {
    const { phone } = z.object({ phone: z.string().min(6).max(20) }).parse(req.query);
    res.json({ success: true, data: await mealPaymentsService.household(phone as string) });
  }),
);

router.get(
  '/member-search',
  FINANCE,
  asyncHandler(async (req, res) => {
    const { q } = z.object({ q: z.string().min(2).max(60) }).parse(req.query);
    res.json({ success: true, data: await mealPaymentsService.searchMembers(q as string) });
  }),
);

// Record money seen on the statement and split it across children. With a
// claimId it settles that claim; without one it is cash or a slip on paper.
router.post(
  '/receipts',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        claimId: claimId.optional(),
        amountCents: money,
        method,
        reference: z.string().max(80).optional(),
        paidOn: date,
        recipientAccount: z.string().max(80).optional(),
        payerName: z.string().max(120).optional(),
        payerPhone: z.string().max(20).optional(),
        allocations: z
          .array(z.object({ memberId: id, amountCents: money, settleArrearsFirst: z.boolean().optional() }))
          .min(1)
          .max(20),
      })
      .parse(req.body);
    const data = await mealPaymentsService.verify(body as any, actorOf(req));
    res.status(201).json({ success: true, data });
  }),
);

router.get(
  '/receipts',
  FINANCE,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealPaymentsService.listReceipts() });
  }),
);

router.post(
  '/receipts/:id/reverse',
  APPROVE,
  asyncHandler(async (req, res) => {
    const { reason } = z.object({ reason: text(200).min(3) }).parse(req.body);
    res.json({ success: true, data: await mealPaymentsService.reverseReceipt(id.parse(req.params.id), reason as string, actorOf(req)) });
  }),
);

router.get(
  '/guardian-statement',
  FINANCE,
  asyncHandler(async (req, res) => {
    const q = z.object({ phone: z.string().min(6).max(20), from: date.optional(), to: date.optional() }).parse(req.query);
    res.json({ success: true, data: await mealPaymentsService.guardianStatement(q.phone as string, { from: q.from, to: q.to }) });
  }),
);

router.get(
  '/programmes/:id/funding-requests',
  FINANCE,
  asyncHandler(async (req, res) => {
    const q = z.object({ from: date, to: date }).parse(req.query);
    res.json({ success: true, data: await mealPaymentsService.fundingRequests(id.parse(req.params.id), q as any) });
  }),
);

router.get(
  '/adjustments',
  FINANCE,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealPaymentsService.listAdjustments() });
  }),
);

router.post(
  '/transfers',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z.object({ fromMemberId: id, toMemberId: id, amountCents: money, reason: text(200).min(3) }).parse(req.body);
    res.status(201).json({ success: true, data: await mealPaymentsService.requestTransfer(body as any, actorOf(req)) });
  }),
);

router.post(
  '/transfers/:id/decide',
  APPROVE,
  asyncHandler(async (req, res) => {
    const body = z.object({ approve: z.boolean(), note: z.string().max(200).optional() }).parse(req.body);
    const data = await mealPaymentsService.decideTransfer(id.parse(req.params.id), body.approve as boolean, actorOf(req), body.note ?? '');
    res.json({ success: true, data });
  }),
);

router.post(
  '/refunds',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z.object({ memberId: id, amountCents: money, reason: text(200).min(3), payTo: z.string().max(120).optional() }).parse(req.body);
    res.status(201).json({ success: true, data: await mealPaymentsService.requestRefund(body as any, actorOf(req)) });
  }),
);

router.post(
  '/refunds/:id/decide',
  APPROVE,
  asyncHandler(async (req, res) => {
    const { approve } = z.object({ approve: z.boolean() }).parse(req.body);
    res.json({ success: true, data: await mealPaymentsService.decideRefund(id.parse(req.params.id), approve as boolean, actorOf(req)) });
  }),
);

router.post(
  '/refunds/:id/cancel',
  FINANCE,
  asyncHandler(async (req, res) => {
    const { reason } = z.object({ reason: text(200).min(3) }).parse(req.body);
    res.json({ success: true, data: await mealPaymentsService.cancelRefund(id.parse(req.params.id), reason as string, actorOf(req)) });
  }),
);

router.post(
  '/refunds/:id/disburse',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z.object({ paidOn: date, method, reference: z.string().max(80).optional() }).parse(req.body);
    res.json({ success: true, data: await mealPaymentsService.disburseRefund(id.parse(req.params.id), body as any, actorOf(req)) });
  }),
);

router.post(
  '/refunds/:id/reconcile',
  FINANCE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealPaymentsService.reconcileRefund(id.parse(req.params.id), actorOf(req)) });
  }),
);

// ── Step 6: the company flow (orders, statements, the company's account) ─────

const dishChoice = z.object({ date, slotId: id, dishId: id.nullable() });

router.put(
  '/programmes/:id/menu-days/:date',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z.object({ dishIds: z.array(id).max(60) }).parse(req.body);
    const data = await mealCompanyService.setDayMenu(id.parse(req.params.id), date.parse(req.params.date), body.dishIds);
    res.json({ success: true, data });
  }),
);

router.get(
  '/programmes/:id/order-links',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCompanyService.orderLinks(id.parse(req.params.id)) });
  }),
);

router.post(
  '/members/:id/order-link/rotate',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCompanyService.rotateLink(id.parse(req.params.id)) });
  }),
);

router.get(
  '/programmes/:id/orders',
  VIEW_OR_SERVE,
  asyncHandler(async (req, res) => {
    const q = z.object({ date }).parse(req.query);
    res.json({ success: true, data: await mealCompanyService.dayOrders(id.parse(req.params.id), q.date) });
  }),
);

router.post(
  '/programmes/:id/orders',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = dishChoice.extend({ memberId: id, reason: text(200).optional() }).parse(req.body);
    const data = await mealCompanyService.setOrder(id.parse(req.params.id), body as any, actorOf(req));
    res.json({ success: true, data });
  }),
);

router.get(
  '/programmes/:id/charges',
  FINANCE,
  asyncHandler(async (req, res) => {
    const q = z.object({ from: date, to: date }).parse(req.query);
    res.json({ success: true, data: await mealCompanyService.previewCharges(id.parse(req.params.id), q.from, q.to) });
  }),
);

router.get(
  '/programmes/:id/account',
  FINANCE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCompanyService.account(id.parse(req.params.id)) });
  }),
);

router.post(
  '/programmes/:id/statements',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z.object({ from: date, to: date }).parse(req.body);
    const data = await mealCompanyService.issueStatement(id.parse(req.params.id), body as any, actorOf(req));
    res.status(201).json({ success: true, data });
  }),
);

router.get(
  '/statements/:id',
  FINANCE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCompanyService.getStatement(id.parse(req.params.id)) });
  }),
);

router.post(
  '/statements/:id/void',
  APPROVE,
  asyncHandler(async (req, res) => {
    const body = z.object({ reason: text(200).min(1) }).parse(req.body);
    res.json({ success: true, data: await mealCompanyService.voidStatement(id.parse(req.params.id), body.reason, actorOf(req)) });
  }),
);

router.post(
  '/statements/:id/credits',
  APPROVE,
  asyncHandler(async (req, res) => {
    const body = z.object({ amountCents: money, reason: text(200).min(1), disputeId: id.optional() }).parse(req.body);
    res.json({ success: true, data: await mealCompanyService.addCredit(id.parse(req.params.id), body as any, actorOf(req)) });
  }),
);

router.post(
  '/statements/:id/disputes',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z.object({ amountCents: money, note: text(400).min(1) }).parse(req.body);
    res.json({ success: true, data: await mealCompanyService.raiseDispute(id.parse(req.params.id), body as any, actorOf(req)) });
  }),
);

router.post(
  '/disputes/:id/reject',
  APPROVE,
  asyncHandler(async (req, res) => {
    const body = z.object({ reason: text(200).min(1) }).parse(req.body);
    res.json({ success: true, data: await mealCompanyService.rejectDispute(id.parse(req.params.id), body.reason, actorOf(req)) });
  }),
);

router.post(
  '/programmes/:id/company-payments',
  FINANCE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({ amountCents: money.max(100_000_000_00), method, reference: text(80).optional(), receivedDate: date, note: text(200).optional() })
      .parse(req.body);
    res.status(201).json({ success: true, data: await mealCompanyService.recordPayment(id.parse(req.params.id), body as any, actorOf(req)) });
  }),
);

router.post(
  '/company-payments/:id/reverse',
  APPROVE,
  asyncHandler(async (req, res) => {
    const body = z.object({ reason: text(200).min(1) }).parse(req.body);
    res.json({ success: true, data: await mealCompanyService.reversePayment(id.parse(req.params.id), body.reason, actorOf(req)) });
  }),
);

// ── Step 7: the programme dashboard ─────────────────────────────────────────

router.get(
  '/dashboard',
  FINANCE,
  asyncHandler(async (req, res) => {
    const q = z.object({ date: date.optional(), from: date.optional(), to: date.optional() }).parse(req.query);
    res.json({ success: true, data: await mealDashboardService.get(q as any) });
  }),
);

// ── How people check in: the store's method, cards, QR codes, photos, terminals ──

const photoUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 4 * 1024 * 1024, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (/^image\/(jpeg|png|webp)$/.test(file.mimetype)) cb(null, true);
    else cb(new Error('Use a JPG, PNG or WebP picture.'));
  },
});

// Anyone who works in the module needs to know the method; only a manager sets it.
router.get(
  '/check-in/settings',
  VIEW_OR_SERVE,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealCheckInService.getSettings() });
  }),
);

router.put(
  '/check-in/settings',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z.object({ method: z.enum(CHECK_IN_METHODS) }).parse(req.body);
    res.json({ success: true, data: await mealCheckInService.setSettings(body as any, actorOf(req)) });
  }),
);

router.get(
  '/members/:id/identity',
  VIEW,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.identity(id.parse(req.params.id)) });
  }),
);

router.put(
  '/members/:id/identity',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({ cardNumber: text(40).nullable().optional(), terminalUserId: text(40).nullable().optional() })
      .parse(req.body);
    res.json({ success: true, data: await mealCheckInService.setIdentity(id.parse(req.params.id), body) });
  }),
);

router.get(
  '/programmes/:id/qr-codes',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.qrCodes(id.parse(req.params.id)) });
  }),
);

// Whether QR codes can go out on WhatsApp now, and how many more today.
router.get(
  '/qr-codes/whatsapp-status',
  MANAGE,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealCheckInService.whatsappStatus() });
  }),
);

// One person's QR code (a picture the app draws) to their main parent.
router.post(
  '/members/:id/qr-code/send',
  MANAGE,
  photoUpload.single('file'),
  uploadErrors,
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) throw new AppError(400, 'The QR picture is missing');
    const data = await mealCheckInService.sendQrToParent(
      id.parse(req.params.id),
      { buffer: req.file.buffer, mimetype: req.file.mimetype },
      actorOf(req),
    );
    res.json({ success: true, data });
  }),
);

// Everyone's prepaid meal card (numbers minted on first ask), for printing.
router.get(
  '/programmes/:id/cards',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.cards(id.parse(req.params.id)) });
  }),
);

router.post(
  '/members/:id/card/replace',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.replaceCard(id.parse(req.params.id)) });
  }),
);

router.post(
  '/members/:id/card/send',
  MANAGE,
  photoUpload.single('file'),
  uploadErrors,
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) throw new AppError(400, 'The card picture is missing');
    const data = await mealCheckInService.sendCardToParent(
      id.parse(req.params.id),
      { buffer: req.file.buffer, mimetype: req.file.mimetype },
      actorOf(req),
    );
    res.json({ success: true, data });
  }),
);

router.post(
  '/members/:id/qr-code/replace',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.replaceQrCode(id.parse(req.params.id)) });
  }),
);

router.post(
  '/members/:id/photo',
  MANAGE,
  photoUpload.single('file'),
  uploadErrors,
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    if (!req.file) throw new AppError(400, 'Choose a picture');
    const data = await mealCheckInService.setPhoto(id.parse(req.params.id), { buffer: req.file.buffer, mimetype: req.file.mimetype });
    res.json({ success: true, data });
  }),
);

router.delete(
  '/members/:id/photo',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.removePhoto(id.parse(req.params.id)) });
  }),
);

// The picture is shown at the serving point, so the server may see it too.
router.get(
  '/members/:id/photo',
  VIEW_OR_SERVE,
  asyncHandler(async (req, res) => {
    const photo = await mealCheckInService.readPhoto(id.parse(req.params.id));
    res.setHeader('Content-Type', photo.mimetype);
    res.setHeader('Cache-Control', 'private, max-age=300');
    res.send(photo.buffer);
  }),
);

// ── Faces enrolled with the scanner app (the BIO_SCANNER method) ──

// Everyone on a programme with their face templates, for the scanner app to
// match on the phone. Biometric data: only the scanner app asks for it.
router.get(
  '/programmes/:id/faces',
  VIEW_OR_SERVE,
  asyncHandler(async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    res.json({ success: true, data: await mealCheckInService.faceRegister(id.parse(req.params.id)) });
  }),
);

// Enrolling a face is the same trust as adding a photo: a manager's action.
router.put(
  '/members/:id/face',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({
        templates: z.array(z.array(z.number()).length(FACE_TEMPLATE_LENGTH)).min(1).max(FACE_MAX_TEMPLATES),
        consentAt: z.string().max(40).nullable().optional(),
        // The reference picture the app took, as base64 JPEG. Optional.
        photoJpegBase64: z.string().max(400_000).nullable().optional(),
      })
      .parse(req.body);
    const photo = body.photoJpegBase64 ? { buffer: Buffer.from(body.photoJpegBase64, 'base64'), mimetype: 'image/jpeg' } : null;
    if (photo && !(photo.buffer.length > 3 && photo.buffer[0] === 0xff && photo.buffer[1] === 0xd8)) {
      throw new AppError(400, 'The picture is not a JPEG');
    }
    const data = await mealCheckInService.setFace(id.parse(req.params.id), { templates: body.templates, consentAt: body.consentAt, photo }, actorOf(req));
    res.json({ success: true, data });
  }),
);

router.delete(
  '/members/:id/face',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.removeFace(id.parse(req.params.id)) });
  }),
);

router.post(
  '/programmes/:id/check-in',
  SERVE,
  asyncHandler(async (req, res) => {
    const body = z
      .object({ code: z.string().min(1).max(300), date, slotId: id, clientEventId: z.string().max(80).optional() })
      .parse(req.body);
    res.json({ success: true, data: await mealCheckInService.checkInByCode(id.parse(req.params.id), body as any, actorOf(req)) });
  }),
);

router.get(
  '/check-in/devices',
  MANAGE,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await mealCheckInService.listDevices() });
  }),
);

router.post(
  '/check-in/devices',
  MANAGE,
  asyncHandler(async (req, res) => {
    const body = z.object({ name: text(60).min(1), programmeId: id, slotId: id.nullable().optional() }).parse(req.body);
    res.status(201).json({ success: true, data: await mealCheckInService.addDevice(body as any, actorOf(req)) });
  }),
);

router.delete(
  '/check-in/devices/:id',
  MANAGE,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await mealCheckInService.removeDevice(id.parse(req.params.id)) });
  }),
);

export default router;
