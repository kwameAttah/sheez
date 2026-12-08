import { randomBytes } from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { AppError } from '../../middleware/errorHandler.js';
import { leadFormService, type LeadFormField } from './lead-form.service.js';

/**
 * Sign-up leads (pre-sales). Platform-level data — top-level Firestore
 * collection, accessed only via the Admin SDK (default-denied to clients).
 *
 * A lead owns an unguessable `token`: the applicant's private link
 * (`/apply/{token}`) where they fill in the store-application form and, from
 * then on, watch its status. Links are ALWAYS bound to a lead — there is no
 * open application URL — so every submission is attributable and a link can be
 * revoked on its own.
 */
function leads() {
  return appDb().collection('sign_up_leads');
}

/** Statuses the console writes. DISMISSED is the retired portal's spelling. */
export const LEAD_STATUSES = ['NEW', 'CONTACTED', 'CONVERTED', 'CLOSED', 'DISMISSED'] as const;

/**
 * One file a shop attached to its application — nearly always a photo of the
 * menu board, sometimes a PDF/Word/Excel price list. Stored on the lead rather
 * than in `answers` so an upload survives a half-filled form, and so a
 * submission can never forge what was actually uploaded.
 */
export interface LeadAttachment {
  id: string;
  /** Which FILE question it was attached to. */
  fieldId: string;
  name: string;
  contentType: string;
  size: number;
  url: string;
  /** GCS object path — kept so a removal can delete the object, not just the row. */
  objectPath: string;
  uploadedAt: Timestamp | null;
}

interface LeadDoc {
  name: string;
  nameLower: string;
  company: string;
  companyLower: string;
  phone: string;
  email?: string | null;
  businessType: string;
  status: string;
  notes: string | null;
  /** Shown to the APPLICANT on their link — staff's public-facing update. */
  publicNote?: string | null;
  /** Unguessable application-link token. */
  token?: string;
  tokenRevoked?: boolean;
  /** Answers keyed by form-field id (see lead-form.service). */
  answers?: Record<string, unknown> | null;
  /** Files the shop sent (menu photos, price lists). */
  attachments?: LeadAttachment[];
  formVersion?: number | null;
  submittedAt?: Timestamp | null;
  openedAt?: Timestamp | null;
  /** LANDING = "Get started" popup, INVITE = created in the console. */
  source?: string;
  invitedBy?: string | null;
  /** Set when the lead was converted into a store from the console. */
  convertedTenantId?: string | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

export function newLeadToken(): string {
  return randomBytes(16).toString('hex');
}

/** Never expose the raw Timestamp or the internal object path to a client. */
function attachmentDto(a: LeadAttachment) {
  return {
    id: a.id,
    fieldId: a.fieldId,
    name: a.name,
    contentType: a.contentType,
    size: a.size,
    url: a.url,
    uploadedAt: a.uploadedAt?.toDate?.() ?? null,
  };
}

/** Most files a shop can attach to one application. */
export const MAX_LEAD_ATTACHMENTS = 12;

function toDto(id: string, d: LeadDoc) {
  return {
    id,
    name: d.name ?? '',
    company: d.company ?? '',
    phone: d.phone ?? '',
    email: d.email ?? null,
    businessType: d.businessType ?? '',
    status: d.status,
    notes: d.notes ?? null,
    publicNote: d.publicNote ?? null,
    token: d.token ?? null,
    tokenRevoked: d.tokenRevoked === true,
    answers: d.answers ?? null,
    attachments: (d.attachments ?? []).map(attachmentDto),
    formVersion: d.formVersion ?? null,
    submitted: !!d.submittedAt,
    submittedAt: d.submittedAt?.toDate?.() ?? null,
    openedAt: d.openedAt?.toDate?.() ?? null,
    source: d.source ?? 'LANDING',
    convertedTenantId: d.convertedTenantId ?? null,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}

export type LeadDto = ReturnType<typeof toDto>;

/**
 * What the APPLICANT sees about their own application. Deliberately excludes
 * the internal `notes` (sales chatter) and everything about other leads.
 */
function toPublicStatus(d: LeadDoc) {
  const submitted = !!d.submittedAt;
  const status = d.status ?? 'NEW';
  const converted = status === 'CONVERTED';
  const closed = status === 'CLOSED' || status === 'DISMISSED';

  const stage = !submitted
    ? 'NOT_STARTED'
    : converted
      ? 'APPROVED'
      : closed
        ? 'CLOSED'
        : status === 'CONTACTED'
          ? 'IN_REVIEW'
          : 'RECEIVED';

  const label = {
    NOT_STARTED: 'Not started',
    RECEIVED: 'Application received',
    IN_REVIEW: 'Our team is on it',
    APPROVED: 'Your shop is ready',
    CLOSED: 'Closed',
  }[stage];

  const message = {
    NOT_STARTED: 'Fill in the form below and send it to us — it takes about 3 minutes.',
    RECEIVED:
      'We have your details. Someone from the onboarding team will call or '
      + 'WhatsApp you, usually within one working day.',
    IN_REVIEW: 'We are setting things up and may contact you if we need anything else.',
    APPROVED:
      'Your shop has been created. Check your email and WhatsApp for the login '
      + 'details we sent you.',
    CLOSED:
      'This application is closed. If that is a surprise, reply to our last '
      + 'message and we will pick it back up.',
  }[stage];

  // Four honest milestones — no fake progress before the applicant acts.
  const steps = [
    { key: 'SENT', title: 'Application sent', done: submitted, at: d.submittedAt?.toDate?.() ?? null },
    { key: 'REVIEW', title: 'Reviewed by our team', done: submitted && (status !== 'NEW' || converted) },
    { key: 'CREATED', title: 'Your shop is created', done: converted },
    { key: 'LIVE', title: 'You get your login', done: converted },
  ];

  return { stage, label, message, steps, publicNote: d.publicNote ?? null, closed };
}

export const leadService = {
  async list(params: { search?: string; status?: string; page?: number; limit?: number }) {
    const { search, status, page = 1, limit = 25 } = params;

    // Low-volume pre-sales data — fetch ordered, filter + paginate in memory
    // (supports case-insensitive "contains", which Firestore can't query).
    const snap = await leads().orderBy('createdAt', 'desc').get();
    let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as LeadDoc }));

    if (status) rows = rows.filter((r) => r.data.status === status);
    if (search) {
      const s = search.toLowerCase();
      rows = rows.filter(
        (r) =>
          (r.data.name ?? '').toLowerCase().includes(s) ||
          (r.data.company ?? '').toLowerCase().includes(s) ||
          (r.data.email ?? '').toLowerCase().includes(s) ||
          (r.data.phone ?? '').toLowerCase().includes(s),
      );
    }

    const total = rows.length;
    const skip = (page - 1) * limit;
    const paged = rows.slice(skip, skip + limit);
    return { leads: paged.map((r) => toDto(r.id, r.data)), total, page, limit };
  },

  async get(id: string): Promise<LeadDto> {
    const doc = await leads().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Lead not found');
    return toDto(doc.id, doc.data() as LeadDoc);
  },

  /**
   * Create a lead + its application link. Used by the console's "New
   * application link" and by the public `POST /api/signup` popup (which passes
   * source LANDING). Everything but the token is optional — an invite can be
   * nothing more than a link you send to a shop you just walked past.
   */
  async create(input: {
    name?: string;
    company?: string;
    phone?: string;
    email?: string;
    businessType?: string;
    source?: 'LANDING' | 'INVITE';
    invitedBy?: string | null;
    notes?: string | null;
  }): Promise<LeadDto> {
    const name = (input.name ?? '').trim();
    const company = (input.company ?? '').trim();
    const now = FieldValue.serverTimestamp();
    const ref = leads().doc();
    await ref.set({
      name,
      nameLower: name.toLowerCase(),
      company,
      companyLower: company.toLowerCase(),
      phone: (input.phone ?? '').trim(),
      email: (input.email ?? '').trim() || null,
      businessType: (input.businessType ?? '').trim(),
      status: 'NEW',
      notes: input.notes ?? null,
      publicNote: null,
      token: newLeadToken(),
      tokenRevoked: false,
      answers: null,
      formVersion: null,
      submittedAt: null,
      openedAt: null,
      source: input.source ?? 'INVITE',
      invitedBy: input.invitedBy ?? null,
      createdAt: now,
      updatedAt: now,
    });
    return this.get(ref.id);
  },

  async update(
    id: string,
    input: {
      status?: string;
      notes?: string | null;
      publicNote?: string | null;
      convertedTenantId?: string;
      tokenRevoked?: boolean;
    },
  ) {
    const ref = leads().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Lead not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.status !== undefined) patch.status = input.status;
    if (input.notes !== undefined) patch.notes = input.notes;
    if (input.publicNote !== undefined) patch.publicNote = input.publicNote;
    if (input.convertedTenantId !== undefined) patch.convertedTenantId = input.convertedTenantId;
    if (input.tokenRevoked !== undefined) patch.tokenRevoked = input.tokenRevoked;
    await ref.set(patch, { merge: true });

    const after = await ref.get();
    return toDto(id, after.data() as LeadDoc);
  },

  /**
   * Mint a fresh application link. Also repairs legacy leads (created before
   * links existed) that have no token at all — which is how an old "Get
   * started" row gets a link to finish the full form.
   */
  async issueToken(id: string, { rotate = false }: { rotate?: boolean } = {}): Promise<LeadDto> {
    const ref = leads().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Lead not found');
    const d = doc.data() as LeadDoc;

    const patch: Record<string, unknown> = {
      tokenRevoked: false,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (rotate || !d.token) patch.token = newLeadToken();
    await ref.set(patch, { merge: true });
    return this.get(id);
  },

  // ---- Public (token-addressed) surface -----------------------------------

  async findByToken(token: string) {
    const snap = await leads().where('token', '==', token).limit(1).get();
    if (snap.empty) throw new AppError(404, 'This application link is not valid.');
    const doc = snap.docs[0];
    const data = doc.data() as LeadDoc;
    if (data.tokenRevoked === true) {
      throw new AppError(410, 'This application link has been turned off. Please ask us for a new one.');
    }
    return { id: doc.id, data };
  },

  /**
   * Everything the public page renders: the form, whatever the applicant has
   * already answered, and where their application currently stands.
   */
  async viewByToken(token: string) {
    const { id, data } = await this.findByToken(token);
    const form = await leadFormService.getPublic();

    // First open is worth knowing (staff can see a link was never touched);
    // fire-and-forget so a write hiccup never blocks the page.
    if (!data.openedAt) {
      leads()
        .doc(id)
        .set({ openedAt: FieldValue.serverTimestamp() }, { merge: true })
        .catch(() => {});
    }

    return {
      form,
      status: toPublicStatus(data),
      answers: data.answers ?? prefillFromLead(data, form.fields),
      attachments: (data.attachments ?? []).map(attachmentDto),
      submitted: !!data.submittedAt,
      /** Locked once the store exists — editing then would mislead the applicant. */
      editable: data.status !== 'CONVERTED' && data.status !== 'CLOSED' && data.status !== 'DISMISSED',
      company: data.company ?? '',
      name: data.name ?? '',
    };
  },

  /**
   * Save an application from the public page. Re-validates every answer
   * against the live form, then hoists the mapped values onto the lead's own
   * columns so the console list and the Add-store wizard keep working off
   * plain fields rather than digging through `answers`.
   */
  async submitByToken(token: string, rawAnswers: Record<string, unknown>) {
    const { id, data } = await this.findByToken(token);
    if (data.status === 'CONVERTED') {
      throw new AppError(409, 'Your shop has already been created from this application.');
    }
    if (data.status === 'CLOSED' || data.status === 'DISMISSED') {
      throw new AppError(409, 'This application is closed. Please ask us for a new link.');
    }

    const form = await leadFormService.getPublic();
    const answers = leadFormService.validateAnswers(form.fields, rawAnswers);

    // A required FILE question is satisfied by a real uploaded file, never by
    // what the submission claims — attachments are written only by the upload
    // endpoint.
    const attached = data.attachments ?? [];
    for (const f of form.fields) {
      if (f.type !== 'FILE' || !f.required || !f.enabled) continue;
      if (!attached.some((a) => a.fieldId === f.id)) {
        throw new AppError(400, `Please attach a file for "${f.label}"`);
      }
    }

    const mapped = leadFormService.mappedValues(form.fields, answers);

    const name = (mapped.ownerName ?? data.name ?? '').trim();
    const company = (mapped.storeName ?? data.company ?? '').trim();

    await leads().doc(id).set(
      {
        answers,
        formVersion: form.version,
        submittedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
        name,
        nameLower: name.toLowerCase(),
        company,
        companyLower: company.toLowerCase(),
        phone: (mapped.ownerPhone ?? data.phone ?? '').trim(),
        email: (mapped.ownerEmail ?? data.email ?? '').trim() || null,
        businessType: (mapped.businessType ?? data.businessType ?? '').trim(),
      },
      { merge: true },
    );

    const after = await leads().doc(id).get();
    const d = after.data() as LeadDoc;
    return { status: toPublicStatus(d), successMessage: form.successMessage };
  },

  /**
   * Attach one file to an application. Uploaded the moment it is picked (not
   * on submit) so a shop filling the form on a patchy connection never loses
   * the menu photo it just took.
   *
   * Files land under a platform-owned `platform/lead-attachments/…` path with
   * a random segment — a lead has no tenant yet, so there is no media library
   * to put them in, and the path must not be enumerable from a known lead id.
   */
  async addAttachment(
    token: string,
    fieldId: string,
    file: { buffer: Buffer; mimetype: string; originalname: string; size: number },
    upload: (
      f: { buffer: Buffer; mimetype: string },
      objectPath: string,
    ) => Promise<string>,
  ) {
    const { id, data } = await this.findByToken(token);
    if (data.status === 'CONVERTED' || data.status === 'CLOSED' || data.status === 'DISMISSED') {
      throw new AppError(409, 'This application is closed, so files can no longer be added.');
    }

    const form = await leadFormService.getPublic();
    const target = form.fields.find((f) => f.id === fieldId && f.type === 'FILE' && f.enabled);
    if (!target) throw new AppError(400, 'That question does not take a file.');

    const existing = data.attachments ?? [];
    if (existing.length >= MAX_LEAD_ATTACHMENTS) {
      throw new AppError(
        400,
        `You can attach up to ${MAX_LEAD_ATTACHMENTS} files. Remove one first.`,
      );
    }

    const attachmentId = randomBytes(8).toString('hex');
    const safeName = file.originalname.replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 120);
    const objectPath = `platform/lead-attachments/${id}/${attachmentId}-${safeName}`;
    const url = await upload({ buffer: file.buffer, mimetype: file.mimetype }, objectPath);

    const record: LeadAttachment = {
      id: attachmentId,
      fieldId,
      name: file.originalname.slice(0, 200),
      contentType: file.mimetype,
      size: file.size,
      url,
      objectPath,
      uploadedAt: Timestamp.now(),
    };
    await leads().doc(id).set(
      {
        attachments: FieldValue.arrayUnion(record as unknown as Record<string, unknown>),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return attachmentDto(record);
  },

  /** Remove a file the shop attached by mistake, object and all. */
  async removeAttachment(
    token: string,
    attachmentId: string,
    deleteObject?: (objectPath: string) => Promise<void>,
  ) {
    const { id, data } = await this.findByToken(token);
    if (data.status === 'CONVERTED' || data.status === 'CLOSED' || data.status === 'DISMISSED') {
      throw new AppError(409, 'This application is closed, so its files can no longer change.');
    }
    const existing = data.attachments ?? [];
    const found = existing.find((a) => a.id === attachmentId);
    if (!found) throw new AppError(404, 'That file is not on this application.');

    await leads().doc(id).set(
      {
        attachments: existing.filter((a) => a.id !== attachmentId),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    // The row is the source of truth; a failed object delete leaves an orphan
    // blob, which is better than a row pointing at a file that is gone.
    if (deleteObject && found.objectPath) {
      await deleteObject(found.objectPath).catch(() => undefined);
    }
    return { id: attachmentId };
  },
};

/**
 * Seed the form from what we already know about a lead (the four fields the
 * landing popup collects), so an invited shop never retypes its own name.
 */
function prefillFromLead(d: LeadDoc, fields: LeadFormField[]): Record<string, unknown> {
  const byMapping: Record<string, string> = {
    storeName: d.company ?? '',
    ownerName: d.name ?? '',
    ownerEmail: d.email ?? '',
    ownerPhone: d.phone ?? '',
    businessType: d.businessType ?? '',
  };
  const out: Record<string, unknown> = {};
  for (const f of fields) {
    if (!f.mapsTo) continue;
    const v = byMapping[f.mapsTo];
    if (!v) continue;
    // Only prefill a choice field when the stored value is still an option.
    if (f.type === 'SELECT' && !f.options.includes(v)) continue;
    out[f.id] = v;
  }
  return out;
}
