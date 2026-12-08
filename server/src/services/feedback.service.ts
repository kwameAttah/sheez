import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { FeedbackFormStatus, SentimentValue } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

type QuestionType = 'ICON_CARDS' | 'TEXT_INPUT' | 'RATING';
type ActionType = 'NEXT_QUESTION' | 'THANK_YOU' | 'FOLLOW_UP_TEXT';

interface OptionEmbed {
  id: string;
  label: string;
  iconName: string | null;
  sortOrder: number;
  sentiment: SentimentValue;
  action: ActionType;
  nextQuestionId: string | null;
  followUpPrompt: string | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface QuestionEmbed {
  id: string;
  text: string;
  type: QuestionType;
  sortOrder: number;
  isRequired: boolean;
  placeholder: string | null;
  options: OptionEmbed[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface FormDoc {
  title: string;
  description: string | null;
  status: FeedbackFormStatus;
  questions: QuestionEmbed[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface ResponseEmbed {
  id: string;
  questionId: string;
  optionId: string | null;
  textResponse: string | null;
  sentiment: SentimentValue | null;
}

interface SubmissionDoc {
  formId: string;
  customerId: string | null;
  customerName: string | null;
  customerPhone: string | null;
  orderNumber: string | null;
  overallSentiment: SentimentValue | null;
  userAgent: string | null;
  responses: ResponseEmbed[];
  completedAt: Timestamp | null;
  createdAt: Timestamp;
}

export interface CreateFormInput {
  title: string;
  description?: string;
}

export interface UpdateFormInput {
  title?: string;
  description?: string;
}

export interface AddQuestionInput {
  text: string;
  type?: QuestionType;
  sortOrder?: number;
  isRequired?: boolean;
  placeholder?: string;
}

export interface UpdateQuestionInput {
  text?: string;
  type?: QuestionType;
  sortOrder?: number;
  isRequired?: boolean;
  placeholder?: string;
}

export interface AddOptionInput {
  label: string;
  iconName?: string;
  sortOrder?: number;
  sentiment?: SentimentValue;
  action?: ActionType;
  nextQuestionId?: string;
  followUpPrompt?: string;
}

export interface UpdateOptionInput {
  label?: string;
  iconName?: string;
  sortOrder?: number;
  sentiment?: SentimentValue;
  action?: ActionType;
  nextQuestionId?: string | null;
  followUpPrompt?: string | null;
}

export interface SubmitFeedbackInput {
  customerPhone?: string;
  orderNumber?: string;
  responses: Array<{ questionId: string; optionId?: string; textResponse?: string }>;
}

export interface SubmissionListParams {
  formId?: string;
  sentiment?: SentimentValue;
  startDate?: string;
  endDate?: string;
  page?: number;
  limit?: number;
}

function forms() {
  return getTenantRoot().collection('feedback_forms');
}
function submissions() {
  return getTenantRoot().collection('feedback_submissions');
}
function customers() {
  return getTenantRoot().collection('customers');
}

function newId() {
  return forms().doc().id;
}

function shapeForm(id: string, data: FormDoc, submissionsCount?: number) {
  return {
    id,
    title: data.title,
    description: data.description,
    status: data.status,
    questions: data.questions
      .slice()
      .sort((a, b) => a.sortOrder - b.sortOrder)
      .map((q) => ({
        id: q.id,
        formId: id,
        text: q.text,
        type: q.type,
        sortOrder: q.sortOrder,
        isRequired: q.isRequired,
        placeholder: q.placeholder,
        options: q.options
          .slice()
          .sort((a, b) => a.sortOrder - b.sortOrder)
          .map((o) => ({
            id: o.id,
            questionId: q.id,
            label: o.label,
            iconName: o.iconName,
            sortOrder: o.sortOrder,
            sentiment: o.sentiment,
            action: o.action,
            nextQuestionId: o.nextQuestionId,
            followUpPrompt: o.followUpPrompt,
            createdAt: o.createdAt.toDate(),
            updatedAt: o.updatedAt.toDate(),
          })),
        createdAt: q.createdAt.toDate(),
        updatedAt: q.updatedAt.toDate(),
      })),
    _count: {
      questions: data.questions.length,
      ...(submissionsCount !== undefined ? { submissions: submissionsCount } : {}),
    },
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

async function countSubmissions(formId: string) {
  const snap = await submissions().where('formId', '==', formId).count().get();
  return snap.data().count;
}

async function findFormByQuestionId(
  questionId: string
): Promise<{ ref: FirebaseFirestore.DocumentReference; data: FormDoc } | null> {
  const all = await forms().get();
  for (const d of all.docs) {
    const data = d.data() as FormDoc;
    if (data.questions.some((q) => q.id === questionId)) return { ref: d.ref, data };
  }
  return null;
}

async function findFormByOptionId(
  optionId: string
): Promise<{
  ref: FirebaseFirestore.DocumentReference;
  data: FormDoc;
  questionIndex: number;
  optionIndex: number;
} | null> {
  const all = await forms().get();
  for (const d of all.docs) {
    const data = d.data() as FormDoc;
    for (let i = 0; i < data.questions.length; i++) {
      const optIdx = data.questions[i].options.findIndex((o) => o.id === optionId);
      if (optIdx !== -1) {
        return { ref: d.ref, data, questionIndex: i, optionIndex: optIdx };
      }
    }
  }
  return null;
}

export const feedbackService = {
  async listForms() {
    const snap = await forms().orderBy('createdAt', 'desc').get();
    const counts = await Promise.all(snap.docs.map((d) => countSubmissions(d.id)));
    return snap.docs.map((d, i) => shapeForm(d.id, d.data() as FormDoc, counts[i]));
  },

  async getFormById(id: string) {
    const doc = await forms().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    const count = await countSubmissions(id);
    return shapeForm(doc.id, doc.data() as FormDoc, count);
  },

  async createForm(input: CreateFormInput) {
    const ref = forms().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      title: input.title,
      description: input.description ?? null,
      status: 'INACTIVE' as FeedbackFormStatus,
      questions: [],
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return shapeForm(ref.id, after.data() as FormDoc, 0);
  },

  async updateForm(id: string, input: UpdateFormInput) {
    const ref = forms().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.title !== undefined) patch.title = input.title;
    if (input.description !== undefined) patch.description = input.description ?? null;
    await ref.update(patch);
    const after = await ref.get();
    return shapeForm(ref.id, after.data() as FormDoc);
  },

  async deleteForm(id: string) {
    const ref = forms().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    await ref.delete();
    return { message: 'Form deleted' };
  },

  async activateForm(id: string) {
    const ref = forms().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    const data = doc.data() as FormDoc;
    if (data.questions.length === 0) {
      throw new AppError(400, 'Form must have at least one question before activation');
    }
    const noOptions = data.questions.find((q) => q.type === 'ICON_CARDS' && q.options.length === 0);
    if (noOptions) {
      throw new AppError(400, `Question "${noOptions.text}" has no options`);
    }

    // Deactivate other active forms.
    const activeSnap = await forms().where('status', '==', 'ACTIVE').get();
    for (const d of activeSnap.docs) {
      if (d.id === id) continue;
      await d.ref.update({
        status: 'INACTIVE' as FeedbackFormStatus,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await ref.update({
      status: 'ACTIVE' as FeedbackFormStatus,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return shapeForm(ref.id, (await ref.get()).data() as FormDoc);
  },

  async deactivateForm(id: string) {
    const ref = forms().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    await ref.update({
      status: 'INACTIVE' as FeedbackFormStatus,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return shapeForm(ref.id, (await ref.get()).data() as FormDoc);
  },

  async addQuestion(formId: string, input: AddQuestionInput) {
    const ref = forms().doc(formId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    const data = doc.data() as FormDoc;
    const ts = Timestamp.now();
    const sortOrder =
      input.sortOrder ?? Math.max(-1, ...data.questions.map((q) => q.sortOrder)) + 1;
    const question: QuestionEmbed = {
      id: newId(),
      text: input.text,
      type: input.type ?? 'ICON_CARDS',
      sortOrder,
      isRequired: input.isRequired ?? true,
      placeholder: input.placeholder ?? null,
      options: [],
      createdAt: ts,
      updatedAt: ts,
    };
    await ref.update({
      questions: [...data.questions, question],
      updatedAt: FieldValue.serverTimestamp(),
    });
    return question;
  },

  async updateQuestion(id: string, input: UpdateQuestionInput) {
    const found = await findFormByQuestionId(id);
    if (!found) throw new AppError(404, 'Question not found');
    const updated = found.data.questions.map((q) => {
      if (q.id !== id) return q;
      return {
        ...q,
        text: input.text ?? q.text,
        type: input.type ?? q.type,
        sortOrder: input.sortOrder ?? q.sortOrder,
        isRequired: input.isRequired ?? q.isRequired,
        placeholder: input.placeholder ?? q.placeholder,
        updatedAt: Timestamp.now(),
      };
    });
    await found.ref.update({
      questions: updated,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return updated.find((q) => q.id === id);
  },

  async deleteQuestion(id: string) {
    const found = await findFormByQuestionId(id);
    if (!found) throw new AppError(404, 'Question not found');
    await found.ref.update({
      questions: found.data.questions.filter((q) => q.id !== id),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { message: 'Question deleted' };
  },

  async reorderQuestions(formId: string, orderedIds: string[]) {
    const ref = forms().doc(formId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Feedback form not found');
    const data = doc.data() as FormDoc;
    const indexMap = new Map(orderedIds.map((id, i) => [id, i]));
    const updated = data.questions
      .map((q) => ({ ...q, sortOrder: indexMap.get(q.id) ?? q.sortOrder, updatedAt: Timestamp.now() }));
    await ref.update({
      questions: updated,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return updated;
  },

  async addOption(questionId: string, input: AddOptionInput) {
    const found = await findFormByQuestionId(questionId);
    if (!found) throw new AppError(404, 'Question not found');
    const ts = Timestamp.now();
    const updated = found.data.questions.map((q) => {
      if (q.id !== questionId) return q;
      const sortOrder =
        input.sortOrder ?? Math.max(-1, ...q.options.map((o) => o.sortOrder)) + 1;
      const option: OptionEmbed = {
        id: newId(),
        label: input.label,
        iconName: input.iconName ?? null,
        sortOrder,
        sentiment: input.sentiment ?? ('NEUTRAL' as SentimentValue),
        action: input.action ?? 'NEXT_QUESTION',
        nextQuestionId: input.nextQuestionId ?? null,
        followUpPrompt: input.followUpPrompt ?? null,
        createdAt: ts,
        updatedAt: ts,
      };
      return { ...q, options: [...q.options, option], updatedAt: ts };
    });
    await found.ref.update({
      questions: updated,
      updatedAt: FieldValue.serverTimestamp(),
    });
    const newOpt = updated
      .flatMap((q) => q.options)
      .find((o) => o.createdAt.toMillis() === ts.toMillis() && o.label === input.label);
    return newOpt;
  },

  async updateOption(id: string, input: UpdateOptionInput) {
    const found = await findFormByOptionId(id);
    if (!found) throw new AppError(404, 'Option not found');
    const updated = [...found.data.questions];
    const q = updated[found.questionIndex];
    const newOptions = q.options.map((o) => {
      if (o.id !== id) return o;
      return {
        ...o,
        label: input.label ?? o.label,
        iconName: input.iconName ?? o.iconName,
        sortOrder: input.sortOrder ?? o.sortOrder,
        sentiment: input.sentiment ?? o.sentiment,
        action: input.action ?? o.action,
        nextQuestionId: input.nextQuestionId ?? o.nextQuestionId,
        followUpPrompt: input.followUpPrompt ?? o.followUpPrompt,
        updatedAt: Timestamp.now(),
      };
    });
    updated[found.questionIndex] = { ...q, options: newOptions, updatedAt: Timestamp.now() };
    await found.ref.update({
      questions: updated,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return newOptions.find((o) => o.id === id);
  },

  async deleteOption(id: string) {
    const found = await findFormByOptionId(id);
    if (!found) throw new AppError(404, 'Option not found');
    const updated = [...found.data.questions];
    const q = updated[found.questionIndex];
    updated[found.questionIndex] = {
      ...q,
      options: q.options.filter((o) => o.id !== id),
      updatedAt: Timestamp.now(),
    };
    await found.ref.update({
      questions: updated,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { message: 'Option deleted' };
  },

  async reorderOptions(questionId: string, orderedIds: string[]) {
    const found = await findFormByQuestionId(questionId);
    if (!found) throw new AppError(404, 'Question not found');
    const updated = [...found.data.questions];
    const idx = updated.findIndex((q) => q.id === questionId);
    const q = updated[idx];
    const indexMap = new Map(orderedIds.map((id, i) => [id, i]));
    updated[idx] = {
      ...q,
      options: q.options.map((o) => ({
        ...o,
        sortOrder: indexMap.get(o.id) ?? o.sortOrder,
        updatedAt: Timestamp.now(),
      })),
      updatedAt: Timestamp.now(),
    };
    await found.ref.update({
      questions: updated,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return updated[idx].options;
  },

  async getActiveForm() {
    const snap = await forms().where('status', '==', 'ACTIVE').limit(1).get();
    if (snap.empty) return null;
    const doc = snap.docs[0];
    return shapeForm(doc.id, doc.data() as FormDoc);
  },

  async createSubmission(input: SubmitFeedbackInput, userAgent?: string) {
    const formSnap = await forms().where('status', '==', 'ACTIVE').limit(1).get();
    if (formSnap.empty) throw new AppError(404, 'No active feedback form available');
    const formDoc = formSnap.docs[0];
    const formData = formDoc.data() as FormDoc;

    let customerId: string | null = null;
    let customerName: string | null = null;
    let customerPhone: string | null = null;
    if (input.customerPhone) {
      const phoneNormalized = input.customerPhone.replace(/[\s\-]/g, '');
      const customerSnap = await customers()
        .where('phoneNormalized', '==', phoneNormalized)
        .limit(1)
        .get();
      if (!customerSnap.empty) {
        const c = customerSnap.docs[0];
        const cdata = c.data() as { name: string; phone: string };
        customerId = c.id;
        customerName = cdata.name;
        customerPhone = cdata.phone;
      }
    }

    // Compute overall sentiment (worst across all responses).
    const sentimentPriority: Record<string, number> = {
      NEGATIVE: 0,
      NEUTRAL: 1,
      POSITIVE: 2,
    };
    let worstSentiment: SentimentValue | null = null;
    const responseEmbeds: ResponseEmbed[] = input.responses.map((resp) => {
      let sentiment: SentimentValue | null = null;
      if (resp.optionId) {
        const question = formData.questions.find((q) =>
          q.options.some((o) => o.id === resp.optionId)
        );
        const option = question?.options.find((o) => o.id === resp.optionId);
        if (option) {
          sentiment = option.sentiment;
          if (
            worstSentiment === null ||
            sentimentPriority[option.sentiment] < sentimentPriority[worstSentiment]
          ) {
            worstSentiment = option.sentiment;
          }
        }
      }
      return {
        id: newId(),
        questionId: resp.questionId,
        optionId: resp.optionId ?? null,
        textResponse: resp.textResponse ?? null,
        sentiment,
      };
    });

    const ref = submissions().doc();
    await ref.set({
      formId: formDoc.id,
      customerId,
      customerName,
      customerPhone,
      orderNumber: input.orderNumber ?? null,
      overallSentiment: worstSentiment,
      userAgent: userAgent ?? null,
      responses: responseEmbeds,
      completedAt: FieldValue.serverTimestamp(),
      createdAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    const data = after.data() as SubmissionDoc;
    return {
      id: ref.id,
      formId: data.formId,
      customerId: data.customerId,
      orderNumber: data.orderNumber,
      overallSentiment: data.overallSentiment,
      userAgent: data.userAgent,
      responses: data.responses,
      completedAt: data.completedAt?.toDate() ?? null,
      createdAt: data.createdAt.toDate(),
    };
  },

  async getSubmissions(params: SubmissionListParams = {}) {
    const { formId, sentiment, startDate, endDate, page = 1, limit = 20 } = params;
    const skip = (page - 1) * limit;
    let q: FirebaseFirestore.Query = submissions();
    if (formId) q = q.where('formId', '==', formId);
    if (sentiment) q = q.where('overallSentiment', '==', sentiment);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

    return {
      data: docsSnap.docs.map((d) => {
        const data = d.data() as SubmissionDoc;
        return {
          id: d.id,
          formId: data.formId,
          customerId: data.customerId,
          customer: data.customerId
            ? { id: data.customerId, name: data.customerName, phone: data.customerPhone }
            : null,
          orderNumber: data.orderNumber,
          overallSentiment: data.overallSentiment,
          userAgent: data.userAgent,
          responses: data.responses,
          completedAt: data.completedAt?.toDate() ?? null,
          createdAt: data.createdAt.toDate(),
        };
      }),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getSubmissionById(id: string) {
    const doc = await submissions().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Submission not found');
    const data = doc.data() as SubmissionDoc;
    return {
      id: doc.id,
      formId: data.formId,
      customerId: data.customerId,
      customer: data.customerId
        ? { id: data.customerId, name: data.customerName, phone: data.customerPhone }
        : null,
      orderNumber: data.orderNumber,
      overallSentiment: data.overallSentiment,
      userAgent: data.userAgent,
      responses: data.responses,
      completedAt: data.completedAt?.toDate() ?? null,
      createdAt: data.createdAt.toDate(),
    };
  },

  async getFormAnalytics(formId: string) {
    const formDoc = await forms().doc(formId).get();
    if (!formDoc.exists) throw new AppError(404, 'Feedback form not found');
    const formData = formDoc.data() as FormDoc;

    const subSnap = await submissions().where('formId', '==', formId).get();
    const totalSubmissions = subSnap.size;
    let positive = 0;
    let neutral = 0;
    let negative = 0;
    const optionCounts = new Map<string, Map<string, number>>(); // questionId -> optionId -> count
    const textCounts = new Map<string, number>(); // questionId -> count

    for (const d of subSnap.docs) {
      const data = d.data() as SubmissionDoc;
      if (data.overallSentiment === 'POSITIVE') positive++;
      else if (data.overallSentiment === 'NEUTRAL') neutral++;
      else if (data.overallSentiment === 'NEGATIVE') negative++;
      for (const r of data.responses) {
        if (r.optionId) {
          const qMap = optionCounts.get(r.questionId) ?? new Map<string, number>();
          qMap.set(r.optionId, (qMap.get(r.optionId) ?? 0) + 1);
          optionCounts.set(r.questionId, qMap);
        } else if (r.textResponse) {
          textCounts.set(r.questionId, (textCounts.get(r.questionId) ?? 0) + 1);
        }
      }
    }

    return {
      totalSubmissions,
      sentimentBreakdown: {
        POSITIVE: positive,
        NEUTRAL: neutral,
        NEGATIVE: negative,
      },
      questions: formData.questions
        .slice()
        .sort((a, b) => a.sortOrder - b.sortOrder)
        .map((q) => ({
          questionId: q.id,
          text: q.text,
          options: q.options
            .slice()
            .sort((a, b) => a.sortOrder - b.sortOrder)
            .map((o) => ({
              optionId: o.id,
              label: o.label,
              iconName: o.iconName,
              sentiment: o.sentiment,
              count: optionCounts.get(q.id)?.get(o.id) ?? 0,
            })),
          textResponseCount: textCounts.get(q.id) ?? 0,
        })),
    };
  },
};
