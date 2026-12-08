#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for STORE APPLICATIONS — the link a shop fills
 * in at `/apply/{token}` to become a store.
 *
 * What this pins, and why each one would hurt:
 *
 *   1. MAPPED FIELDS ARE LOCKED. The five answers that become the store
 *      (name, owner name, owner email, phone, business type) can be relabelled
 *      but never deleted, retyped, hidden or re-id'd by a form edit. Drop one
 *      and every application taken afterwards converts to a half-empty store —
 *      silently, because the form still "works".
 *
 *   2. ANSWERS ARE VALIDATED AGAINST THE LIVE FORM. Unknown keys are dropped
 *      and choice answers must be real options, so an old tab or a hand-rolled
 *      POST can't write arbitrary data onto a lead.
 *
 *   3. SUBMITTING HOISTS THE MAPPED VALUES onto the lead's own columns. The
 *      console list, the search, and the Add-store wizard all read those plain
 *      fields — if the hoist stops, a completed application looks blank in the
 *      console.
 *
 *   4. THE TOKEN IS THE WHOLE GATE, and a revoked one is dead. There is no
 *      open application URL; every link belongs to exactly one lead.
 *
 *   5. A CONVERTED (or closed) APPLICATION IS READ-ONLY. Letting someone edit
 *      an application after their store exists would show them a form that no
 *      longer changes anything.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-lead-applications.ts'
 */

import { appDb } from '../src/lib/firestore.js';
import { leadService } from '../src/services/super-admin/lead.service.js';
import {
  DEFAULT_LEAD_FORM,
  leadFormService,
} from '../src/services/super-admin/lead-form.service.js';

let pass = 0;
let fail = 0;

function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}

async function expectReject(fn: () => Promise<unknown>): Promise<{ status?: number; message?: string }> {
  try {
    await fn();
    return {};
  } catch (err) {
    const e = err as { statusCode?: number; message?: string };
    return { status: e.statusCode, message: e.message };
  }
}

/** The template as a plain array the "console" would PUT back. */
function templateFields() {
  return DEFAULT_LEAD_FORM.fields.map((f) => ({ ...f, options: [...f.options] }));
}

async function run() {
  // ---- the form seeds itself --------------------------------------------
  const seeded = await leadFormService.get();
  check('first read seeds the starter template', seeded.fields.length === DEFAULT_LEAD_FORM.fields.length);
  check('the template covers all five store fields',
    new Set(seeded.fields.filter((f) => f.mapsTo).map((f) => f.mapsTo)).size === 5);

  // ---- 1. mapped fields are locked ---------------------------------------
  const dropped = await expectReject(() =>
    leadFormService.update({ fields: templateFields().filter((f) => f.mapsTo !== 'ownerEmail') }, 'test'),
  );
  check('deleting a store-creating field is refused', dropped.status === 400, `got ${dropped.status}`);

  const retyped = await expectReject(() =>
    leadFormService.update(
      { fields: templateFields().map((f) => (f.mapsTo === 'ownerEmail' ? { ...f, id: 'email2' } : f)) },
      'test',
    ),
  );
  check('renaming a mapped field id is refused', retyped.status === 400, `got ${retyped.status}`);

  const twice = await expectReject(() =>
    leadFormService.update(
      {
        fields: [
          ...templateFields(),
          { id: 'other_email', label: 'Other email', type: 'EMAIL', section: 'About you', mapsTo: 'ownerEmail' },
        ],
      },
      'test',
    ),
  );
  check('two fields claiming the same store field is refused', twice.status === 400);

  // A legal edit: reword + hide a NON-mapped field, and try to hide a mapped
  // one (which must be silently re-enabled rather than accepted).
  const edited = await leadFormService.update(
    {
      title: 'Join Sheez',
      fields: templateFields().map((f) => {
        if (f.id === 'ownerEmail') return { ...f, label: 'Best email for you', enabled: false, required: false };
        if (f.id === 'role') return { ...f, enabled: false };
        return f;
      }),
    },
    'test@sheez',
  );
  const email = edited.fields.find((f) => f.id === 'ownerEmail')!;
  check('a mapped field can be relabelled', email.label === 'Best email for you');
  check('…but cannot be hidden', email.enabled === true);
  check('…and stays required', email.required === true);
  check('a normal field CAN be hidden', edited.fields.find((f) => f.id === 'role')!.enabled === false);
  check('the version moves on every save', edited.version === seeded.version + 1);
  check('page text is editable', edited.title === 'Join Sheez');

  const hidden = await leadFormService.getPublic();
  check('hidden fields never reach the applicant', !hidden.fields.some((f) => f.id === 'role'));

  // Adding a brand-new question is the everyday case and must just work.
  const grown = await leadFormService.update(
    {
      fields: [
        ...templateFields(),
        {
          id: 'hearAboutUs',
          label: 'How did you hear about us?',
          type: 'SELECT',
          section: 'Getting set up',
          options: ['A friend', 'Instagram', 'A Sheez shop', 'Other'],
        },
      ],
    },
    'test',
  );
  check('a new question can be added', grown.fields.some((f) => f.id === 'hearAboutUs'));

  const noOptions = await expectReject(() =>
    leadFormService.update(
      { fields: [...templateFields(), { id: 'blank', label: 'Pick one', type: 'SELECT', section: 'x' }] },
      'test',
    ),
  );
  check('a choice question with no options is refused', noOptions.status === 400);

  // ---- 2/3/4. an application, end to end ---------------------------------
  const lead = await leadService.create({
    company: 'Mama Aku Kitchen',
    phone: '0241234567',
    source: 'INVITE',
    invitedBy: 'staff@sheez',
  });
  check('a new lead gets a link token', !!lead.token && lead.token.length >= 16);
  check('a new lead starts NEW and unsubmitted', lead.status === 'NEW' && !lead.submitted);

  const badToken = await expectReject(() => leadService.viewByToken('not-a-real-token'));
  check('an unknown token 404s', badToken.status === 404, `got ${badToken.status}`);

  const view = await leadService.viewByToken(lead.token!);
  check('the view carries the form', view.form.fields.length > 0);
  check('the view prefills what we already know', view.answers.storeName === 'Mama Aku Kitchen');
  check('an untouched application reads NOT_STARTED', view.status.stage === 'NOT_STARTED');
  check('an untouched application is editable', view.editable === true);

  // Opening stamps openedAt (fire-and-forget, so give it a beat).
  await new Promise((r) => setTimeout(r, 250));
  check('opening the link is recorded', (await leadService.get(lead.id)).openedAt !== null);

  const missing = await expectReject(() =>
    leadService.submitByToken(lead.token!, { storeName: 'Mama Aku Kitchen' }),
  );
  check('a submission missing a required answer is refused', missing.status === 400);

  const badOption = await expectReject(() =>
    leadService.submitByToken(lead.token!, {
      storeName: 'Mama Aku Kitchen',
      ownerName: 'Ama Mensah',
      ownerEmail: 'ama@example.com',
      ownerPhone: '0241234567',
      businessType: 'Interstellar Freight',
    }),
  );
  check('an answer outside the allowed options is refused', badOption.status === 400);

  const badEmail = await expectReject(() =>
    leadService.submitByToken(lead.token!, {
      storeName: 'Mama Aku Kitchen',
      ownerName: 'Ama Mensah',
      ownerEmail: 'not-an-email',
      ownerPhone: '0241234567',
      businessType: 'Restaurant',
    }),
  );
  check('a malformed email is refused', badEmail.status === 400);

  const submitted = await leadService.submitByToken(lead.token!, {
    storeName: 'Mama Aku Kitchen',
    ownerName: 'Ama Mensah',
    ownerEmail: 'AMA@example.com',
    ownerPhone: '0241234567',
    businessType: 'Restaurant',
    city: 'Accra',
    channels: ['Walk-in counter', 'WhatsApp', 'Teleportation'],
    wantsOnlinePayments: true,
    staffCount: '6',
    hearAboutUs: 'A friend',
    smuggledField: 'should never be stored',
  });
  check('a complete application is accepted', submitted.status.stage === 'RECEIVED');
  check('the first milestone is done', submitted.status.steps[0].done === true);
  check('later milestones are not', submitted.status.steps[2].done === false);

  const after = await leadService.get(lead.id);
  check('unknown keys are dropped', after.answers?.smuggledField === undefined);
  check('choice answers outside the options are dropped',
    JSON.stringify(after.answers?.channels) === JSON.stringify(['Walk-in counter', 'WhatsApp']));
  check('a number answer is stored as a number', after.answers?.staffCount === 6);
  check('a tickbox is stored as a boolean', after.answers?.wantsOnlinePayments === true);
  check('the mapped email is hoisted onto the lead', after.email === 'AMA@example.com');
  check('the mapped owner name is hoisted', after.name === 'Ama Mensah');
  check('the mapped business type is hoisted', after.businessType === 'Restaurant');
  check('the submission is stamped', after.submitted && after.submittedAt !== null);
  check('the form version is recorded', after.formVersion === grown.version);

  // Search reads the hoisted columns — a completed application must be findable.
  const found = await leadService.list({ search: 'ama@example' });
  check('a completed application is searchable by email', found.leads.some((l) => l.id === lead.id));

  // Re-submitting is allowed while the lead is still open.
  const again = await leadService.submitByToken(lead.token!, {
    storeName: 'Mama Aku Kitchen & Grill',
    ownerName: 'Ama Mensah',
    ownerEmail: 'ama@example.com',
    ownerPhone: '0241234567',
    businessType: 'Restaurant',
    city: 'Accra',
  });
  check('an open application can be updated', again.status.stage === 'RECEIVED');
  check('the update replaces the mapped value',
    (await leadService.get(lead.id)).company === 'Mama Aku Kitchen & Grill');

  // ---- the applicant-facing status ---------------------------------------
  await leadService.update(lead.id, {
    status: 'CONTACTED',
    notes: 'Internal: haggling over the plan',
    publicNote: 'We tried calling you on Tuesday.',
  });
  const inReview = await leadService.viewByToken(lead.token!);
  check('staff progress shows on the link', inReview.status.stage === 'IN_REVIEW');
  check('the review milestone lights up', inReview.status.steps[1].done === true);
  check('the public note reaches the applicant',
    inReview.status.publicNote === 'We tried calling you on Tuesday.');
  check('internal notes NEVER reach the applicant',
    !JSON.stringify(inReview).includes('haggling'));

  // ---- 5. converted is read-only -----------------------------------------
  await leadService.update(lead.id, { status: 'CONVERTED', convertedTenantId: 'tenant-x' });
  const done = await leadService.viewByToken(lead.token!);
  check('a converted application reads APPROVED', done.status.stage === 'APPROVED');
  check('every milestone is done', done.status.steps.every((s) => s.done));
  check('a converted application is read-only', done.editable === false);

  const lateEdit = await expectReject(() =>
    leadService.submitByToken(lead.token!, {
      storeName: 'Renamed after the fact',
      ownerName: 'Ama Mensah',
      ownerEmail: 'ama@example.com',
      ownerPhone: '0241234567',
      businessType: 'Restaurant',
      city: 'Accra',
    }),
  );
  check('editing after conversion is refused', lateEdit.status === 409, `got ${lateEdit.status}`);

  // ---- link lifecycle -----------------------------------------------------
  const other = await leadService.create({ company: 'Second Shop', source: 'INVITE' });
  await leadService.update(other.id, { tokenRevoked: true });
  const revoked = await expectReject(() => leadService.viewByToken(other.token!));
  check('a revoked link is dead', revoked.status === 410, `got ${revoked.status}`);

  const restored = await leadService.issueToken(other.id);
  check('issuing a link un-revokes it', restored.tokenRevoked === false);
  check('…and keeps the same URL', restored.token === other.token);

  const rotated = await leadService.issueToken(other.id, { rotate: true });
  check('rotating mints a different token', rotated.token !== other.token);
  const oldLink = await expectReject(() => leadService.viewByToken(other.token!));
  check('the rotated-away link stops working', oldLink.status === 404);

  // A lead from before links existed has no token at all.
  const legacyRef = appDb().collection('sign_up_leads').doc();
  await legacyRef.set({
    name: 'Kofi Owusu',
    nameLower: 'kofi owusu',
    company: 'Old Lead Shop',
    companyLower: 'old lead shop',
    phone: '0209999999',
    businessType: 'Bakery',
    status: 'NEW',
    notes: null,
    createdAt: new Date(),
    updatedAt: new Date(),
  });
  const legacy = await leadService.get(legacyRef.id);
  check('a pre-link lead reads without a token', legacy.token === null);
  const repaired = await leadService.issueToken(legacyRef.id);
  check('…and can be given one on demand', !!repaired.token);
  const legacyView = await leadService.viewByToken(repaired.token!);
  check('…whose form is prefilled from what we already knew',
    legacyView.answers.storeName === 'Old Lead Shop' && legacyView.answers.businessType === 'Bakery');

  // ---- attachments (the menu) ---------------------------------------------
  // Uploads never touch GCS here; the service takes the uploader as an
  // argument so the emulator test drives it with a stub.
  const uploaded: string[] = [];
  const fakeUpload = async (_f: { buffer: Buffer; mimetype: string }, path: string) => {
    uploaded.push(path);
    return `https://storage.example/${path}`;
  };
  const deleted: string[] = [];
  const fakeDelete = async (path: string) => {
    deleted.push(path);
  };
  const file = (name: string, type = 'image/jpeg') => ({
    buffer: Buffer.from('menu-board-photo'),
    mimetype: type,
    originalname: name,
    size: 16,
  });

  const menuLead = await leadService.create({ company: 'Menu Shop', source: 'INVITE' });

  const wrongField = await expectReject(() =>
    leadService.addAttachment(menuLead.token!, 'city', file('a.jpg'), fakeUpload),
  );
  check('attaching to a non-file question is refused', wrongField.status === 400);

  const a1 = await leadService.addAttachment(
    menuLead.token!,
    'menuFiles',
    file('menu board.jpg'),
    fakeUpload,
  );
  check('a menu photo attaches', a1.name === 'menu board.jpg' && a1.fieldId === 'menuFiles');
  check('the object path is namespaced to the lead',
    uploaded[0].startsWith(`platform/lead-attachments/${menuLead.id}/`));
  check('…and is not enumerable from the lead id (random segment)',
    /\/[0-9a-f]{16}-menu_board\.jpg$/.test(uploaded[0]), uploaded[0]);
  check('the filename is sanitised', !uploaded[0].includes(' '));

  await leadService.addAttachment(
    menuLead.token!,
    'menuFiles',
    file('prices.xlsx',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'),
    fakeUpload,
  );
  const withFiles = await leadService.get(menuLead.id);
  check('multiple files stack up on the lead', withFiles.attachments.length === 2);
  check('the console sees the file names',
    withFiles.attachments.map((a) => a.name).includes('prices.xlsx'));
  // The public URL legitimately contains the path (that is what a GCS URL is);
  // what must not leak is the internal `objectPath` FIELD, which is the handle
  // a client could use to ask us to delete an arbitrary object.
  check('the internal objectPath field never reaches a client',
    withFiles.attachments.every((a) => !('objectPath' in a)));

  const publicView = await leadService.viewByToken(menuLead.token!);
  check('the applicant sees what they already uploaded', publicView.attachments.length === 2);

  // A submission cannot invent attachments — they are written only by upload.
  await leadService.submitByToken(menuLead.token!, {
    storeName: 'Menu Shop',
    ownerName: 'Kofi Owusu',
    ownerEmail: 'kofi@example.com',
    ownerPhone: '0201112222',
    businessType: 'Restaurant',
    city: 'Kumasi',
    menuFiles: [{ name: 'forged.pdf', url: 'https://evil.example/x' }],
    menuCategories: 'Rice dishes\nSoups\nDrinks',
  });
  const afterSubmit = await leadService.get(menuLead.id);
  check('a submission cannot forge an attachment', afterSubmit.attachments.length === 2);
  check('…and the forged value is not stored as an answer',
    afterSubmit.answers?.menuFiles === undefined);
  check('the menu categories answer is kept',
    String(afterSubmit.answers?.menuCategories).includes('Soups'));

  const removed = await leadService.removeAttachment(menuLead.token!, a1.id, fakeDelete);
  check('a file can be removed', removed.id === a1.id);
  check('…and its object is deleted too', deleted.length === 1);
  check('…leaving the others alone', (await leadService.get(menuLead.id)).attachments.length === 1);

  const gone = await expectReject(() =>
    leadService.removeAttachment(menuLead.token!, 'no-such-id', fakeDelete),
  );
  check('removing a file that is not there 404s', gone.status === 404);

  // Required FILE questions are satisfied by real uploads, not by answers.
  await leadFormService.update(
    {
      fields: templateFields().map((f) =>
        f.id === 'menuFiles' ? { ...f, required: true } : f),
    },
    'test',
  );
  const noFile = await leadService.create({ company: 'No Menu Shop', source: 'INVITE' });
  const missingFile = await expectReject(() =>
    leadService.submitByToken(noFile.token!, {
      storeName: 'No Menu Shop',
      ownerName: 'Abena Sarpong',
      ownerEmail: 'abena@example.com',
      ownerPhone: '0203334444',
      businessType: 'Bakery',
      city: 'Accra',
      menuFiles: ['pretend.pdf'],
    }),
  );
  check('a required attachment cannot be satisfied by an answer',
    missingFile.status === 400, `got ${missingFile.status}`);

  await leadService.addAttachment(noFile.token!, 'menuFiles', file('real.jpg'), fakeUpload);
  const nowOk = await leadService.submitByToken(noFile.token!, {
    storeName: 'No Menu Shop',
    ownerName: 'Abena Sarpong',
    ownerEmail: 'abena@example.com',
    ownerPhone: '0203334444',
    businessType: 'Bakery',
    city: 'Accra',
  });
  check('…and IS satisfied by a real upload', nowOk.status.stage === 'RECEIVED');

  // A closed application stops accepting files.
  await leadService.update(noFile.id, { status: 'CONVERTED', convertedTenantId: 't2' });
  const lateFile = await expectReject(() =>
    leadService.addAttachment(noFile.token!, 'menuFiles', file('late.jpg'), fakeUpload),
  );
  check('a converted application refuses new files', lateFile.status === 409);

  // ---- reset --------------------------------------------------------------
  const beforeReset = (await leadFormService.get()).version;
  const reset = await leadFormService.reset('test');
  check('reset restores the template', reset.fields.length === DEFAULT_LEAD_FORM.fields.length);
  check('reset keeps the version counter moving', reset.version === beforeReset + 1);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log('\nStore application (leads) test\n');
  await run();
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
