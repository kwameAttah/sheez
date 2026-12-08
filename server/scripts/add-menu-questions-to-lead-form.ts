#!/usr/bin/env tsx
/**
 * Add the "Your menu" questions to an ALREADY-SEEDED store-application form.
 *
 * The form is seeded from `DEFAULT_LEAD_FORM` exactly once, on first read, and
 * is then owned by whoever edits it in the console. So growing the template
 * does nothing for an installation that already has a form — its questions are
 * whatever is stored. "Reset to template" would pick the new ones up but
 * throws away every edit staff have made, which is not a fair trade for adding
 * a section.
 *
 * This appends only the template questions that are MISSING (matched by id)
 * and leaves everything else exactly as it is. Idempotent: run it twice and
 * the second run reports nothing to do. `--dry-run` prints the plan.
 *
 *   cd server
 *   npx tsx scripts/add-menu-questions-to-lead-form.ts --dry-run
 *   npx tsx scripts/add-menu-questions-to-lead-form.ts
 *
 * Against production, use the deploy account's credentials, e.g.
 *   GOOGLE_APPLICATION_CREDENTIALS=../sheez-firebase-adminsdk-*.json
 */

import {
  DEFAULT_LEAD_FORM,
  leadFormService,
  type LeadFormField,
} from '../src/services/super-admin/lead-form.service.js';

/** The section this script is responsible for. */
const SECTION = 'Your menu';

const dryRun = process.argv.includes('--dry-run');

async function main() {
  const current = await leadFormService.get();
  const have = new Set(current.fields.map((f) => f.id));

  const wanted = DEFAULT_LEAD_FORM.fields.filter((f) => f.section === SECTION);
  const missing = wanted.filter((f) => !have.has(f.id));

  // A question that belongs to this section but is sitting in an older one
  // (`menuReady` shipped under "Getting set up" before the menu section
  // existed). Worth moving, because the builder deliberately reorders only
  // WITHIN a section — leaving it behind would strand it there with no way to
  // bring it across from the UI.
  const wantedIds = new Set(wanted.map((f) => f.id));
  const misplaced = current.fields.filter(
    (f) => wantedIds.has(f.id) && f.section !== SECTION,
  );

  console.log(`\nApplication form v${current.version} — ${current.fields.length} questions`);
  console.log(`Template "${SECTION}" questions: ${wanted.map((f) => f.id).join(', ')}`);

  if (missing.length === 0 && misplaced.length === 0) {
    console.log('\n✓ Nothing to do — every "Your menu" question is already in place.\n');
    return;
  }

  if (missing.length > 0) {
    console.log(`\nWill ADD ${missing.length}:`);
    for (const f of missing) {
      console.log(`   + ${f.id.padEnd(16)} ${f.type.padEnd(10)} ${f.label}`);
    }
  }
  if (misplaced.length > 0) {
    console.log(`\nWill MOVE ${misplaced.length} into "${SECTION}":`);
    for (const f of misplaced) {
      console.log(`   → ${f.id.padEnd(16)} from "${f.section}"`);
    }
  }

  // Pull any misplaced ones out first so the whole section ends up contiguous
  // in the order the template declares.
  const misplacedIds = new Set(misplaced.map((f) => f.id));
  const fields: LeadFormField[] = current.fields.filter((f) => !misplacedIds.has(f.id));

  const incoming: LeadFormField[] = wanted
    .filter((f) => misplacedIds.has(f.id) || !have.has(f.id))
    .map((tpl) => {
      // A moved question keeps every edit staff made to it — only its section
      // changes.
      const existing = misplaced.find((f) => f.id === tpl.id);
      return existing
        ? { ...existing, section: SECTION }
        : { ...tpl, options: [...tpl.options] };
    });

  // Keep sections contiguous: beside any question already in this section,
  // otherwise before "Getting set up" (the closing section), otherwise at the end.
  let insertAt = fields.length;
  const lastOfSection = fields.map((f) => f.section).lastIndexOf(SECTION);
  if (lastOfSection >= 0) {
    insertAt = lastOfSection + 1;
  } else {
    const closing = fields.findIndex((f) => f.section === 'Getting set up');
    if (closing >= 0) insertAt = closing;
  }
  fields.splice(insertAt, 0, ...incoming);

  if (dryRun) {
    console.log('\n(dry run — nothing written)\n');
    return;
  }

  const saved = await leadFormService.update({ fields }, 'add-menu-questions script');
  console.log(
    `\n✓ Saved v${saved.version} — ${saved.fields.length} questions ` +
      `(${saved.fields.filter((f) => f.section === SECTION).length} in "${SECTION}").\n`,
  );
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error(err);
    process.exit(1);
  });
