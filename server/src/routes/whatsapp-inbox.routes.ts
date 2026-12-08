import { Router, type NextFunction, type Request, type Response } from 'express';
import multer from 'multer';
import { z } from 'zod';
import { authenticate } from '../middleware/auth.js';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';
import { featureGuard } from '../middleware/featureGuard.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { tenantStorage } from '../lib/tenant-context.js';
import {
  MAX_OUTBOUND_MEDIA_BYTES,
  WHATSAPP_INBOX_FEATURE_KEY,
  whatsappInboxService,
  type Actor,
} from '../services/whatsapp-inbox.service.js';

/**
 * WhatsApp inbox — `/api/whatsapp-inbox/*`.
 *
 * EVERY route sits behind `featureGuard('whatsapp_inbox')`: the platform feature
 * is OFF by default, so for a store that has not been switched on in the System
 * console this whole surface is a 403 and nothing else changes.
 *
 * Two permissions, deliberately separate: `whatsapp_inbox.view` reads customers'
 * private messages and attachments; `whatsapp_inbox.reply` speaks as the store.
 */
const router = Router();
router.use(authenticate, featureGuard(WHATSAPP_INBOX_FEATURE_KEY));

const VIEW = requirePermission('whatsapp_inbox.view');
const REPLY = requirePermission('whatsapp_inbox.reply');

const actorOf = (req: Request): Actor => ({ id: req.user!.id, name: req.user!.name });
const chatId = z.string().min(1).max(80).regex(/^[a-z0-9_]+$/);
const messageId = z.string().min(1).max(200).regex(/^[A-Za-z0-9_.@-]+$/);
const page = z.object({
  limit: z.coerce.number().int().min(1).max(100).optional(),
  before: z.string().max(40).optional(),
});

// What staff may send. Wider than images on purpose: a statement or a menu is a
// PDF or a spreadsheet as often as it is a photo.
const OUTBOUND_MIME = [
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/gif',
  'application/pdf',
  'text/plain',
  'text/csv',
  'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'audio/mpeg',
  'audio/ogg',
  'audio/mp4',
];

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: MAX_OUTBOUND_MEDIA_BYTES, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (OUTBOUND_MIME.includes(file.mimetype.toLowerCase())) cb(null, true);
    else cb(new Error('That file type cannot be sent. Send a photo, PDF, document or spreadsheet.'));
  },
});

// A plain multer reject would surface as an opaque 500; say what was wrong.
const uploadErrors = (err: Error, _req: Request, _res: Response, next: NextFunction) => {
  if (!err) return next();
  const tooBig = err instanceof multer.MulterError && err.code === 'LIMIT_FILE_SIZE';
  next(new AppError(400, tooBig ? 'That file is larger than 8MB' : err.message));
};

// multer parses the body on its own callback chain and drops the request's
// AsyncLocalStorage, so every tenant-scoped read after an upload throws "No
// tenant context" unless it is put back. Same fix as the media, product and
// customer-import uploads.
const restoreTenantContext = (req: Request, _res: Response, next: NextFunction) => {
  tenantStorage.run({ tenantId: req.tenantId!, tenantSlug: req.tenantSlug! }, () => next());
};

router.get(
  '/chats',
  VIEW,
  asyncHandler(async (req, res) => {
    const q = page.extend({ q: z.string().max(80).optional() }).parse(req.query);
    res.json({ success: true, data: await whatsappInboxService.listChats(q) });
  }),
);

router.get(
  '/unread',
  VIEW,
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await whatsappInboxService.unreadSummary() });
  }),
);

// Start a conversation with a number that has not written in yet.
router.post(
  '/chats',
  REPLY,
  asyncHandler(async (req, res) => {
    const { phone } = z.object({ phone: z.string().min(6).max(20) }).parse(req.body);
    res.status(201).json({ success: true, data: await whatsappInboxService.openChatWithPhone(phone) });
  }),
);

router.get(
  '/chats/:chatId/messages',
  VIEW,
  asyncHandler(async (req, res) => {
    const id = chatId.parse(req.params.chatId);
    res.json({ success: true, data: await whatsappInboxService.listMessages(id, page.parse(req.query)) });
  }),
);

router.post(
  '/chats/:chatId/read',
  VIEW,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await whatsappInboxService.markRead(chatId.parse(req.params.chatId)) });
  }),
);

router.post(
  '/chats/:chatId/messages',
  REPLY,
  asyncHandler(async (req, res) => {
    const id = chatId.parse(req.params.chatId);
    const { text } = z.object({ text: z.string().min(1).max(4000) }).parse(req.body);
    const data = await whatsappInboxService.sendText(id, text, actorOf(req));
    res.status(201).json({ success: true, data });
  }),
);

// multipart: `file` + optional `caption`.
router.post(
  '/chats/:chatId/media',
  REPLY,
  upload.single('file'),
  uploadErrors,
  restoreTenantContext,
  asyncHandler(async (req, res) => {
    const id = chatId.parse(req.params.chatId);
    if (!req.file) throw new AppError(400, 'No file uploaded');
    const caption = typeof req.body?.caption === 'string' ? req.body.caption.slice(0, 1000) : '';
    const data = await whatsappInboxService.sendFile(id, req.file, caption, actorOf(req));
    res.status(201).json({ success: true, data });
  }),
);

// The attachment's bytes. This is the ONLY way a file leaves storage: there is
// no public URL, so a slip is readable only by signed-in staff with the key.
router.get(
  '/chats/:chatId/messages/:messageId/media',
  VIEW,
  asyncHandler(async (req, res) => {
    const file = await whatsappInboxService.readMedia(
      chatId.parse(req.params.chatId),
      messageId.parse(req.params.messageId),
    );
    res.setHeader('Content-Type', file.mimetype);
    res.setHeader('Content-Length', String(file.buffer.length));
    res.setHeader('Content-Disposition', `inline; filename="${file.filename.replace(/"/g, '')}"`);
    res.setHeader('Cache-Control', 'private, no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.send(file.buffer);
  }),
);

router.get(
  '/chats/:chatId/contact',
  VIEW,
  asyncHandler(async (req, res) => {
    res.json({ success: true, data: await whatsappInboxService.contact(chatId.parse(req.params.chatId)) });
  }),
);

// Saving a sender as a customer writes to the customer list, so it needs the
// customer permission as well as the inbox one.
router.post(
  '/chats/:chatId/customer',
  VIEW,
  requirePermission('customers.create'),
  asyncHandler(async (req, res) => {
    const body = z
      .object({ name: z.string().trim().min(1).max(120), phone: z.string().max(20).optional() })
      .parse(req.body);
    const data = await whatsappInboxService.saveAsCustomer(chatId.parse(req.params.chatId), {
      name: body.name as string,
      phone: body.phone,
    });
    res.json({ success: true, data });
  }),
);

export default router;
