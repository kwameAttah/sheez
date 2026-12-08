import { Router, type NextFunction, type Request, type Response } from 'express';
import multer from 'multer';
import { z } from 'zod';
import { AppError, asyncHandler } from '../middleware/errorHandler.js';
import { leadService } from '../services/super-admin/lead.service.js';
import { deleteObject, uploadPublicObject } from '../services/media.service.js';

/**
 * The public store-application page (`/apply/{token}`). No auth: the whole
 * gate is the unguessable token, which always belongs to exactly one lead —
 * there is no open application URL, so nobody can apply without a link we
 * issued (console "New application link", or the landing "Get started" popup,
 * which mints one for the person who just filled it in).
 *
 * The token addresses a single lead and nothing else: these endpoints can
 * read and write that one application and expose no other platform data.
 */

const router = Router();

const tokenSchema = z.object({ token: z.string().min(8).max(128) });

// GET /api/apply/:token — form + saved answers + attachments + where it stands.
router.get(
  '/:token',
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const data = await leadService.viewByToken(token);
    res.json({ success: true, data });
  }),
);

// POST /api/apply/:token — submit (or re-submit) the application.
const submitSchema = z.object({
  answers: z.record(z.string(), z.unknown()).default({}),
});

router.post(
  '/:token',
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const { answers } = submitSchema.parse(req.body ?? {});
    const data = await leadService.submitByToken(token, answers);
    res.json({ success: true, data });
  }),
);

// ---------------------------------------------------------------------------
// Attachments — how a shop actually hands over its menu.
//
// Almost no shop has a spreadsheet of items; they have a photo of the board, a
// PDF, or a Word/Excel file someone typed once. Accepting those verbatim is
// the difference between onboarding in a day and chasing a menu for a week.
//
// The type gate is at the boundary (multer `fileFilter` plus a 400-translating
// error middleware — a plain multer reject would otherwise surface as an
// opaque 500 to someone who has never seen our product). Same shape as the
// device-evidence upload, widened from images to documents.
// ---------------------------------------------------------------------------

const MENU_UPLOAD_MIME = [
  // photos of a menu board — by far the common case
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/gif',
  'image/heic',
  'image/heif',
  // documents
  'application/pdf',
  'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/vnd.oasis.opendocument.text',
  'application/vnd.oasis.opendocument.spreadsheet',
  'text/csv',
  'text/plain',
];

const MAX_UPLOAD_BYTES = 15 * 1024 * 1024;

const attachmentUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: MAX_UPLOAD_BYTES, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (MENU_UPLOAD_MIME.includes(file.mimetype.toLowerCase())) {
      cb(null, true);
    } else {
      cb(
        new Error(
          'That file type is not supported. Send a photo, PDF, Word document or spreadsheet.',
        ),
      );
    }
  },
});

const attachmentUploadErrors = (
  err: Error,
  _req: Request,
  _res: Response,
  next: NextFunction,
) => {
  if (!err) return next();
  const tooBig = err instanceof multer.MulterError && err.code === 'LIMIT_FILE_SIZE';
  next(new AppError(400, tooBig ? 'That file is larger than 15MB' : err.message));
};

// POST /api/apply/:token/attachment — multipart `file` + `fieldId`.
// Uploaded as soon as it is picked, so a patchy connection never costs the
// shop the menu photo it just took.
router.post(
  '/:token/attachment',
  attachmentUpload.single('file'),
  attachmentUploadErrors,
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const fieldId = typeof req.body?.fieldId === 'string' ? req.body.fieldId.trim() : '';
    if (!fieldId) throw new AppError(400, 'Missing fieldId');
    if (!req.file) throw new AppError(400, 'No file uploaded');

    const data = await leadService.addAttachment(token, fieldId, req.file, uploadPublicObject);
    res.status(201).json({ success: true, data });
  }),
);

// DELETE /api/apply/:token/attachment/:attachmentId — remove a wrong file.
router.delete(
  '/:token/attachment/:attachmentId',
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const { attachmentId } = z
      .object({ attachmentId: z.string().min(1).max(64) })
      .parse(req.params);
    const data = await leadService.removeAttachment(token, attachmentId, deleteObject);
    res.json({ success: true, data });
  }),
);

export default router;
