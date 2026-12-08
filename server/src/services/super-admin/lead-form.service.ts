import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { AppError } from '../../middleware/errorHandler.js';

/**
 * The store-application form — one platform-owned definition, edited in the
 * console (Console → Application form) and rendered on the public
 * `/apply/{token}` page.
 *
 * Two rules make this safe to hand to staff:
 *
 *  1. **Mapped fields are locked.** A field with `mapsTo` feeds the Add-store
 *     wizard (store name, owner name, owner email, phone, business type), so it
 *     can't be deleted, retyped or disabled — otherwise a "harmless" form edit
 *     silently breaks conversion for every application taken afterwards.
 *     Everything else about it (label, help text, placeholder, options, order,
 *     section) is free to edit, which is what staff actually want to change.
 *  2. **Field ids are stable and never reused.** Answers are stored keyed by
 *     field id, so renaming a label keeps historical answers readable; deleting
 *     a field hides it from new applications but leaves old answers intact
 *     (the console renders unknown keys under "Other answers").
 */

export const LEAD_FIELD_TYPES = [
  'TEXT',
  'TEXTAREA',
  'EMAIL',
  'PHONE',
  'NUMBER',
  'SELECT',
  'MULTISELECT',
  'CHECKBOX',
  /**
   * Attachments (menu photo, PDF, Word, Excel/CSV). Unlike every other type,
   * a FILE answer does NOT live in `answers`: files are uploaded one at a time
   * to `POST /api/apply/:token/attachment` as they are picked, so a half-filled
   * application never loses them, and they are stored on the lead's
   * `attachments` list keyed by field id.
   */
  'FILE',
] as const;
export type LeadFieldType = (typeof LEAD_FIELD_TYPES)[number];

/** The store-creation inputs an application can fill in. */
export const LEAD_FIELD_MAPPINGS = [
  'storeName',
  'ownerName',
  'ownerEmail',
  'ownerPhone',
  'businessType',
] as const;
export type LeadFieldMapping = (typeof LEAD_FIELD_MAPPINGS)[number];

/** Mapped fields that must stay required — conversion cannot run without them. */
const ALWAYS_REQUIRED: ReadonlySet<LeadFieldMapping> = new Set([
  'storeName',
  'ownerName',
  'ownerEmail',
]);

export interface LeadFormField {
  id: string;
  label: string;
  type: LeadFieldType;
  required: boolean;
  enabled: boolean;
  placeholder: string | null;
  helpText: string | null;
  options: string[];
  section: string;
  sortOrder: number;
  mapsTo: LeadFieldMapping | null;
}

export interface LeadForm {
  title: string;
  intro: string;
  successMessage: string;
  fields: LeadFormField[];
  version: number;
  updatedAt: Date | null;
  updatedBy: string | null;
}

function field(f: Partial<LeadFormField> & Pick<LeadFormField, 'id' | 'label' | 'section'>): LeadFormField {
  return {
    type: 'TEXT',
    required: false,
    enabled: true,
    placeholder: null,
    helpText: null,
    options: [],
    sortOrder: 0,
    mapsTo: null,
    ...f,
  };
}

/**
 * The starter template. Staff edit from here — "Reset to template" puts it back.
 * Ordered by section; `sortOrder` is packed on read/save so the array order and
 * the numbers can never disagree.
 */
export const DEFAULT_LEAD_FORM: Omit<LeadForm, 'version' | 'updatedAt' | 'updatedBy'> = {
  title: 'Set up your shop on Sheez',
  intro:
    'Tell us about your business and we will have your point of sale, menu and '
    + 'online ordering ready for you. It takes about 3 minutes — you can come '
    + 'back to this link any time to finish or check progress.',
  successMessage:
    'Thanks! Your application is with our onboarding team. We will call or '
    + 'WhatsApp you on the number you gave us — usually within one working day.',
  fields: [
    // ---- About you ----
    field({
      id: 'ownerName',
      label: 'Your full name',
      section: 'About you',
      required: true,
      mapsTo: 'ownerName',
      placeholder: 'e.g. Ama Mensah',
    }),
    field({
      id: 'ownerEmail',
      label: 'Email address',
      section: 'About you',
      type: 'EMAIL',
      required: true,
      mapsTo: 'ownerEmail',
      helpText: 'This becomes the login for your shop, so use one you check.',
      placeholder: 'you@example.com',
    }),
    field({
      id: 'ownerPhone',
      label: 'Phone / WhatsApp number',
      section: 'About you',
      type: 'PHONE',
      required: true,
      mapsTo: 'ownerPhone',
      placeholder: 'e.g. 024 123 4567',
    }),
    field({
      id: 'role',
      label: 'Your role in the business',
      section: 'About you',
      type: 'SELECT',
      options: ['Owner', 'Manager', 'Partner / co-owner', 'Other'],
    }),

    // ---- Your business ----
    field({
      id: 'storeName',
      label: 'Business name',
      section: 'Your business',
      required: true,
      mapsTo: 'storeName',
      helpText: 'Exactly as you want it printed on receipts.',
      placeholder: "e.g. Mama Aku's Kitchen",
    }),
    field({
      id: 'businessType',
      label: 'Type of business',
      section: 'Your business',
      type: 'SELECT',
      required: true,
      mapsTo: 'businessType',
      options: [
        'Quick Service',
        'Restaurant',
        'Bakery',
        'Street Food',
        'Specialty',
        'Catering',
        'Other',
      ],
    }),
    field({
      id: 'city',
      label: 'City / town',
      section: 'Your business',
      required: true,
      placeholder: 'e.g. Accra',
    }),
    field({
      id: 'address',
      label: 'Where is the shop?',
      section: 'Your business',
      type: 'TEXTAREA',
      placeholder: 'Landmark, street or digital address',
    }),
    field({
      id: 'branchCount',
      label: 'How many locations?',
      section: 'Your business',
      type: 'SELECT',
      options: ['Just one', '2 – 3', '4 – 10', 'More than 10'],
    }),

    // ---- How you sell today ----
    field({
      id: 'currentSystem',
      label: 'What do you use to record sales today?',
      section: 'How you sell today',
      type: 'SELECT',
      options: ['Pen and paper', 'Excel / Google Sheets', 'Another POS system', 'Nothing yet'],
    }),
    field({
      id: 'dailyOrders',
      label: 'Roughly how many orders a day?',
      section: 'How you sell today',
      type: 'SELECT',
      options: ['Under 20', '20 – 50', '50 – 200', 'More than 200'],
    }),
    field({
      id: 'channels',
      label: 'How do customers order?',
      section: 'How you sell today',
      type: 'MULTISELECT',
      helpText: 'Pick all that apply.',
      options: [
        'Walk-in counter',
        'Phone calls',
        'WhatsApp',
        'Delivery riders',
        'Online / website',
        'Pre-orders & catering',
      ],
    }),
    field({
      id: 'staffCount',
      label: 'How many staff will use the system?',
      section: 'How you sell today',
      type: 'NUMBER',
      placeholder: 'e.g. 4',
    }),

    // ---- Your menu ----
    // The single biggest chunk of onboarding work is typing in a shop's menu.
    // Almost none of them have a spreadsheet — they have a photo of the board
    // or a Word file — so the form takes whatever they already have rather
    // than asking them to key in items one by one.
    field({
      id: 'menuReady',
      label: 'Do you have your menu and prices ready?',
      section: 'Your menu',
      type: 'SELECT',
      options: ['Yes, ready to share', 'Partly — still deciding prices', 'Not yet'],
    }),
    field({
      id: 'menuFiles',
      label: 'Send us your menu',
      section: 'Your menu',
      type: 'FILE',
      helpText:
        'A photo of your menu board, a PDF, a Word document or a spreadsheet — '
        + 'whatever you already have. Add as many as you like and we will type '
        + 'it all in for you.',
    }),
    field({
      id: 'menuCategories',
      label: 'What sections does your menu have?',
      section: 'Your menu',
      type: 'TEXTAREA',
      helpText: 'One per line, or separated by commas. This becomes your categories.',
      placeholder: 'e.g. Rice dishes, Soups, Grills, Sides, Drinks',
    }),
    field({
      id: 'menuItemCount',
      label: 'Roughly how many items do you sell?',
      section: 'Your menu',
      type: 'SELECT',
      options: ['Under 20', '20 – 50', '50 – 100', 'More than 100'],
    }),
    field({
      id: 'priceListNotes',
      label: 'Anything we should know about your prices?',
      section: 'Your menu',
      type: 'TEXTAREA',
      placeholder:
        'e.g. Sizes are small/large, takeaway packs cost extra, weekend prices differ…',
    }),

    // ---- Getting set up ----
    field({
      id: 'wantsOnlinePayments',
      label: 'I want to accept mobile money / card payments',
      section: 'Getting set up',
      type: 'CHECKBOX',
    }),
    field({
      id: 'goLiveWhen',
      label: 'When would you like to go live?',
      section: 'Getting set up',
      type: 'SELECT',
      options: ['As soon as possible', 'Within 2 weeks', 'Within a month', 'Just exploring'],
    }),
    field({
      id: 'extraNotes',
      label: 'Anything else we should know?',
      section: 'Getting set up',
      type: 'TEXTAREA',
      placeholder: 'Special requests, questions, the tricky bits of your setup…',
    }),
  ],
};

function formRef() {
  return appDb().collection('platform_config').doc('lead_form');
}

/** Pack sortOrder to array position so order and numbers never disagree. */
function renumber(fields: LeadFormField[]): LeadFormField[] {
  return fields.map((f, i) => ({ ...f, sortOrder: i }));
}

function normalizeField(raw: any, index: number): LeadFormField {
  const type: LeadFieldType = LEAD_FIELD_TYPES.includes(raw?.type) ? raw.type : 'TEXT';
  const mapsTo: LeadFieldMapping | null = LEAD_FIELD_MAPPINGS.includes(raw?.mapsTo)
    ? raw.mapsTo
    : null;
  const options = Array.isArray(raw?.options)
    ? raw.options.map((o: unknown) => String(o).trim()).filter(Boolean).slice(0, 40)
    : [];
  return {
    id: String(raw?.id ?? '').trim(),
    label: String(raw?.label ?? '').trim(),
    type,
    required: raw?.required === true,
    enabled: raw?.enabled !== false,
    placeholder: raw?.placeholder ? String(raw.placeholder).trim().slice(0, 160) : null,
    helpText: raw?.helpText ? String(raw.helpText).trim().slice(0, 400) : null,
    options,
    section: String(raw?.section ?? 'Your business').trim() || 'Your business',
    sortOrder: index,
    mapsTo,
  };
}

export const leadFormService = {
  /** The live definition, seeding the default template on first read. */
  async get(): Promise<LeadForm> {
    const snap = await formRef().get();
    if (!snap.exists) {
      await formRef().set({
        ...DEFAULT_LEAD_FORM,
        version: 1,
        updatedAt: FieldValue.serverTimestamp(),
        updatedBy: null,
      });
      return { ...DEFAULT_LEAD_FORM, version: 1, updatedAt: null, updatedBy: null };
    }
    const d = snap.data() as any;
    const fields: LeadFormField[] = Array.isArray(d.fields)
      ? renumber(d.fields.map(normalizeField))
      : [...DEFAULT_LEAD_FORM.fields];
    return {
      title: d.title || DEFAULT_LEAD_FORM.title,
      intro: d.intro ?? DEFAULT_LEAD_FORM.intro,
      successMessage: d.successMessage || DEFAULT_LEAD_FORM.successMessage,
      fields,
      version: typeof d.version === 'number' ? d.version : 1,
      updatedAt: (d.updatedAt as Timestamp | undefined)?.toDate?.() ?? null,
      updatedBy: d.updatedBy ?? null,
    };
  },

  /** Only the fields an applicant should see, in display order. */
  async getPublic(): Promise<Pick<LeadForm, 'title' | 'intro' | 'successMessage' | 'version'> & {
    fields: LeadFormField[];
  }> {
    const form = await this.get();
    return {
      title: form.title,
      intro: form.intro,
      successMessage: form.successMessage,
      version: form.version,
      fields: form.fields.filter((f) => f.enabled),
    };
  },

  /**
   * Replace the definition. Validates the whole form and re-asserts every
   * locked (mapped) field against the template, so a mapped field can never be
   * dropped, retyped, disabled or made optional by an edit from the console.
   */
  async update(
    input: {
      title?: string;
      intro?: string;
      successMessage?: string;
      fields: unknown[];
    },
    updatedBy: string | null,
  ): Promise<LeadForm> {
    const current = await this.get();
    const incoming = renumber(input.fields.map(normalizeField));

    const seen = new Set<string>();
    for (const f of incoming) {
      if (!f.id) throw new AppError(400, 'Every field needs an id');
      if (!/^[a-zA-Z0-9_]{1,48}$/.test(f.id)) {
        throw new AppError(400, `Field id "${f.id}" must be letters, numbers or underscores`);
      }
      if (seen.has(f.id)) throw new AppError(400, `Duplicate field id "${f.id}"`);
      seen.add(f.id);
      if (!f.label) throw new AppError(400, 'Every field needs a label');
      if ((f.type === 'SELECT' || f.type === 'MULTISELECT') && f.options.length === 0) {
        throw new AppError(400, `"${f.label}" is a choice field, so it needs at least one option`);
      }
    }
    if (incoming.length > 60) throw new AppError(400, 'A form can have at most 60 fields');

    // Locked fields: present, same id/type/mapping, enabled, and still required
    // where conversion depends on them. Label/help/options/order stay editable.
    const byMapping = new Map<LeadFieldMapping, LeadFormField>();
    for (const f of incoming) {
      if (!f.mapsTo) continue;
      if (byMapping.has(f.mapsTo)) {
        throw new AppError(
          400,
          `Two questions both claim to be the store's ${f.mapsTo} — only one can.`,
        );
      }
      byMapping.set(f.mapsTo, f);
    }
    for (const tpl of DEFAULT_LEAD_FORM.fields) {
      if (!tpl.mapsTo) continue;
      const live = byMapping.get(tpl.mapsTo);
      if (!live) {
        throw new AppError(
          400,
          `"${tpl.label}" is used to create the store, so it can't be removed from the form.`,
        );
      }
      // The id is the key every stored answer is filed under, so a mapped
      // field keeps its canonical id forever — renaming one would orphan the
      // answers of every application already taken.
      if (live.id !== tpl.id) {
        throw new AppError(
          400,
          `"${tpl.label}" must keep its id "${tpl.id}" — it is how existing applications store that answer.`,
        );
      }
      live.type = tpl.type;
      live.enabled = true;
      if (ALWAYS_REQUIRED.has(tpl.mapsTo)) live.required = true;
      if (tpl.options.length && live.options.length === 0) live.options = [...tpl.options];
    }

    const next = {
      title: (input.title ?? current.title).trim() || DEFAULT_LEAD_FORM.title,
      intro: (input.intro ?? current.intro).trim(),
      successMessage:
        (input.successMessage ?? current.successMessage).trim() ||
        DEFAULT_LEAD_FORM.successMessage,
      fields: incoming,
      version: current.version + 1,
      updatedAt: FieldValue.serverTimestamp(),
      updatedBy,
    };
    await formRef().set(next);
    return this.get();
  },

  /** Put the starter template back (keeps the version counter moving). */
  async reset(updatedBy: string | null): Promise<LeadForm> {
    const current = await this.get();
    await formRef().set({
      ...DEFAULT_LEAD_FORM,
      version: current.version + 1,
      updatedAt: FieldValue.serverTimestamp(),
      updatedBy,
    });
    return this.get();
  },

  /**
   * Validate + coerce one submission against the live form. Returns answers
   * keyed by field id, with unknown keys dropped (an old link can't inject
   * arbitrary data) and disabled fields ignored.
   */
  validateAnswers(
    fields: LeadFormField[],
    raw: Record<string, unknown>,
  ): Record<string, string | number | boolean | string[]> {
    const out: Record<string, string | number | boolean | string[]> = {};
    for (const f of fields) {
      if (!f.enabled) continue;
      // Attachments are uploaded as they are picked and live on the lead's
      // `attachments` list, not in `answers` — so a submission can never
      // overwrite (or forge) what was actually uploaded. Required-ness is
      // checked against the real files in `submitByToken`.
      if (f.type === 'FILE') continue;
      const v = raw[f.id];
      const missing =
        v === undefined ||
        v === null ||
        (typeof v === 'string' && v.trim() === '') ||
        (Array.isArray(v) && v.length === 0);

      // A required tickbox means "must agree" — anything else makes marking one
      // required meaningless.
      if (f.type === 'CHECKBOX') {
        const on = v === true || v === 'true';
        if (f.required && !on) throw new AppError(400, `Please tick "${f.label}"`);
        out[f.id] = on;
        continue;
      }

      if (missing) {
        if (f.required) throw new AppError(400, `"${f.label}" is required`);
        continue;
      }

      switch (f.type) {
        case 'NUMBER': {
          const n = Number(v);
          if (!Number.isFinite(n)) throw new AppError(400, `"${f.label}" must be a number`);
          out[f.id] = n;
          break;
        }
        case 'MULTISELECT': {
          const list = (Array.isArray(v) ? v : [v])
            .map((x) => String(x).trim())
            .filter((x) => f.options.includes(x));
          if (f.required && list.length === 0) {
            throw new AppError(400, `Choose at least one option for "${f.label}"`);
          }
          out[f.id] = list;
          break;
        }
        case 'SELECT': {
          const s = String(v).trim();
          if (!f.options.includes(s)) {
            throw new AppError(400, `"${s}" is not an option for "${f.label}"`);
          }
          out[f.id] = s;
          break;
        }
        case 'EMAIL': {
          const s = String(v).trim().slice(0, 200);
          if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(s)) {
            throw new AppError(400, `"${f.label}" must be a valid email address`);
          }
          out[f.id] = s;
          break;
        }
        default:
          out[f.id] = String(v).trim().slice(0, 2000);
      }
    }
    return out;
  },

  /** Pull the store-creation inputs out of a submission. */
  mappedValues(fields: LeadFormField[], answers: Record<string, unknown>) {
    const out: Partial<Record<LeadFieldMapping, string>> = {};
    for (const f of fields) {
      if (!f.mapsTo) continue;
      const v = answers[f.id];
      if (v === undefined || v === null || v === '') continue;
      out[f.mapsTo] = String(v).trim();
    }
    return out;
  },
};
