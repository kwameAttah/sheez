import { Router } from 'express';
import { z } from 'zod';
import { feedbackService } from '../services/feedback.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { featureGuard } from '../middleware/featureGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// All admin feedback routes require authentication + manager role, and the
// tenant's `feedback_system` entitlement (customer-facing submission in
// public.routes.ts checks the flag independently).
router.use(authenticate, requirePermission('feedback.manage'), featureGuard('feedback_system'));

// ==================== Forms ====================

// GET /api/feedback/forms
router.get(
  '/forms',
  asyncHandler(async (_req, res) => {
    const forms = await feedbackService.listForms();
    res.json({ success: true, data: forms });
  })
);

// POST /api/feedback/forms
router.post(
  '/forms',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      title: z.string().min(1, 'Title is required'),
      description: z.string().optional(),
    });
    const input = schema.parse(req.body);
    const form = await feedbackService.createForm(input);
    res.status(201).json({ success: true, data: form });
  })
);

// GET /api/feedback/forms/:id
router.get(
  '/forms/:id',
  asyncHandler(async (req, res) => {
    const form = await feedbackService.getFormById(req.params.id);
    res.json({ success: true, data: form });
  })
);

// PUT /api/feedback/forms/:id
router.put(
  '/forms/:id',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      title: z.string().min(1).optional(),
      description: z.string().optional(),
    });
    const input = schema.parse(req.body);
    const form = await feedbackService.updateForm(req.params.id, input);
    res.json({ success: true, data: form });
  })
);

// DELETE /api/feedback/forms/:id
router.delete(
  '/forms/:id',
  asyncHandler(async (req, res) => {
    await feedbackService.deleteForm(req.params.id);
    res.json({ success: true, message: 'Form deleted' });
  })
);

// ==================== Activation ====================

// POST /api/feedback/forms/:id/activate
router.post(
  '/forms/:id/activate',
  asyncHandler(async (req, res) => {
    const form = await feedbackService.activateForm(req.params.id);
    res.json({ success: true, data: form });
  })
);

// POST /api/feedback/forms/:id/deactivate
router.post(
  '/forms/:id/deactivate',
  asyncHandler(async (req, res) => {
    const form = await feedbackService.deactivateForm(req.params.id);
    res.json({ success: true, data: form });
  })
);

// ==================== Questions ====================

// POST /api/feedback/forms/:formId/questions
router.post(
  '/forms/:formId/questions',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      text: z.string().min(1, 'Question text is required'),
      type: z.enum(['ICON_CARDS', 'TEXT_INPUT', 'RATING']).optional(),
      sortOrder: z.number().int().optional(),
      isRequired: z.boolean().optional(),
      placeholder: z.string().optional(),
    });
    const input = schema.parse(req.body);
    const question = await feedbackService.addQuestion(req.params.formId, input);
    res.status(201).json({ success: true, data: question });
  })
);

// PUT /api/feedback/questions/:id
router.put(
  '/questions/:id',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      text: z.string().min(1).optional(),
      type: z.enum(['ICON_CARDS', 'TEXT_INPUT', 'RATING']).optional(),
      sortOrder: z.number().int().optional(),
      isRequired: z.boolean().optional(),
      placeholder: z.string().optional(),
    });
    const input = schema.parse(req.body);
    const question = await feedbackService.updateQuestion(req.params.id, input);
    res.json({ success: true, data: question });
  })
);

// DELETE /api/feedback/questions/:id
router.delete(
  '/questions/:id',
  asyncHandler(async (req, res) => {
    await feedbackService.deleteQuestion(req.params.id);
    res.json({ success: true, message: 'Question deleted' });
  })
);

// PUT /api/feedback/forms/:formId/questions/reorder
router.put(
  '/forms/:formId/questions/reorder',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      orderedIds: z.array(z.string()).min(1),
    });
    const { orderedIds } = schema.parse(req.body);
    await feedbackService.reorderQuestions(req.params.formId, orderedIds);
    res.json({ success: true, message: 'Questions reordered' });
  })
);

// ==================== Options ====================

// POST /api/feedback/questions/:questionId/options
router.post(
  '/questions/:questionId/options',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      label: z.string().min(1, 'Label is required'),
      iconName: z.string().optional(),
      sortOrder: z.number().int().optional(),
      sentiment: z.enum(['POSITIVE', 'NEUTRAL', 'NEGATIVE']).optional(),
      action: z.enum(['NEXT_QUESTION', 'THANK_YOU', 'FOLLOW_UP_TEXT']).optional(),
      nextQuestionId: z.string().optional(),
      followUpPrompt: z.string().optional(),
    });
    const input = schema.parse(req.body);
    const option = await feedbackService.addOption(req.params.questionId, input);
    res.status(201).json({ success: true, data: option });
  })
);

// PUT /api/feedback/options/:id
router.put(
  '/options/:id',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      label: z.string().min(1).optional(),
      iconName: z.string().optional(),
      sortOrder: z.number().int().optional(),
      sentiment: z.enum(['POSITIVE', 'NEUTRAL', 'NEGATIVE']).optional(),
      action: z.enum(['NEXT_QUESTION', 'THANK_YOU', 'FOLLOW_UP_TEXT']).optional(),
      nextQuestionId: z.string().nullable().optional(),
      followUpPrompt: z.string().nullable().optional(),
    });
    const input = schema.parse(req.body);
    const option = await feedbackService.updateOption(req.params.id, input);
    res.json({ success: true, data: option });
  })
);

// DELETE /api/feedback/options/:id
router.delete(
  '/options/:id',
  asyncHandler(async (req, res) => {
    await feedbackService.deleteOption(req.params.id);
    res.json({ success: true, message: 'Option deleted' });
  })
);

// PUT /api/feedback/questions/:questionId/options/reorder
router.put(
  '/questions/:questionId/options/reorder',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      orderedIds: z.array(z.string()).min(1),
    });
    const { orderedIds } = schema.parse(req.body);
    await feedbackService.reorderOptions(req.params.questionId, orderedIds);
    res.json({ success: true, message: 'Options reordered' });
  })
);

// ==================== Submissions & Analytics ====================

// GET /api/feedback/submissions
router.get(
  '/submissions',
  asyncHandler(async (req, res) => {
    const { formId, sentiment, startDate, endDate, page, limit } = req.query;
    const result = await feedbackService.getSubmissions({
      formId: formId as string,
      sentiment: sentiment as any,
      startDate: startDate as string,
      endDate: endDate as string,
      page: page ? Number(page) : undefined,
      limit: limit ? Number(limit) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/feedback/submissions/:id
router.get(
  '/submissions/:id',
  asyncHandler(async (req, res) => {
    const submission = await feedbackService.getSubmissionById(req.params.id);
    res.json({ success: true, data: submission });
  })
);

// GET /api/feedback/forms/:id/analytics
router.get(
  '/forms/:id/analytics',
  asyncHandler(async (req, res) => {
    const analytics = await feedbackService.getFormAnalytics(req.params.id);
    res.json({ success: true, data: analytics });
  })
);

export default router;
