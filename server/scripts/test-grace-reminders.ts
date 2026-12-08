#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for grace-period SMS reminders.
 *
 * What is worth pinning here is not "does it send" but the four things that
 * decide whether a shop owner is told once, twice, or never:
 *
 *   1. **The window is GRACE, both ends.** A store still inside its paid period
 *      gets nothing, and a store already blocked gets nothing. Texting the first
 *      is noise; texting the second is a lie ("renew to keep access" — they have
 *      already lost it) that we pay per message to tell.
 *   2. **Cadence measured from the last SUCCESSFUL send, not a day grid.** A
 *      provider outage on day 3 must not swallow that reminder: the next run has
 *      to see "4 days since we got through" and send. Pinned by failing a send
 *      and checking the retry.
 *   3. **One message per store per day, whatever races.** The scheduler, a
 *      manual "Run now" and a retry all hit the same per-day claim.
 *   4. **The final day always sends, exactly once.** It is the one message that
 *      cannot be late, and also the one that must not repeat.
 *
 * Plus the two ways a store in grace legitimately gets NOTHING — no phone
 * number, no renewal price — which must be LOGGED, not silent, because "the
 * job looks like it ran and nobody was told" is the failure mode this whole
 * feature exists to prevent.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-grace-reminders.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import {
  decideGraceReminder,
  EMPTY_REMINDER_STATE,
  type GraceReminderState,
} from '../src/lib/grace-reminder-schedule.js';
import { graceReminderService, renderTemplate } from '../src/services/grace-reminder.service.js';
import { smsSender } from '../src/services/sms-sender.service.js';
import { calculateSmsParts } from '../src/lib/sms-parts.js';
import { encrypt } from '../src/lib/encryption.js';

// The emulator carries no secrets. Give encrypt/decrypt a key so the seeded
// gateway credentials round-trip through the SAME code path prod uses (a
// plaintext seed makes getSmsConfigRaw report an unconfigured gateway).
process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

const DAY = 86_400_000;

const IN_GRACE = 'test-grace-in';
const CURRENT = 'test-grace-current';
const BLOCKED = 'test-grace-blocked';
const NO_PHONE = 'test-grace-nophone';
const NO_PRICE = 'test-grace-noprice';
const NO_BILLING = 'test-grace-nobilling';
const SETTINGS_PHONE = 'test-grace-settingsphone';
const ALL = [IN_GRACE, CURRENT, BLOCKED, NO_PHONE, NO_PRICE, NO_BILLING, SETTINGS_PHONE];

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
function eq(name: string, actual: unknown, expected: unknown) {
  check(name, actual === expected, `expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

/** A billing map shaped exactly like the denormalized `tenants/{id}.billing`. */
function billing(opts: {
  mode: 'TRIAL' | 'SUBSCRIPTION';
  expiresAtMs: number;
  graceDays: number;
  priceCents?: number | null;
}) {
  return {
    mode: opts.mode,
    expiresAt: Timestamp.fromMillis(opts.expiresAtMs),
    warnDays: 7,
    graceDays: opts.graceDays,
    warnMessage: null,
    monthlyPriceCents: opts.priceCents === undefined ? 15000 : opts.priceCents,
    minMonths: 1,
  };
}

// --- the fake provider -----------------------------------------------------
// The dispatcher is the only thing standing between this test and a real SMS
// bill, so it is replaced wholesale rather than stubbed at the HTTP layer.
const sent: Array<{ to: string; content: string; sender: string | null }> = [];
let nextSendFails = false;
const realSend = smsSender.send.bind(smsSender);
(smsSender as any).send = async (bundle: any, msg: { to: string; content: string }) => {
  if (nextSendFails) {
    nextSendFails = false;
    return { success: false, errorMessage: 'simulated provider outage' };
  }
  sent.push({ to: msg.to, content: msg.content, sender: bundle.senderId ?? null });
  return { success: true, messageId: `msg-${sent.length}` };
};

async function seed(nowMs: number) {
  const db = appDb();
  // Platform SMS gateway: enabled, BMS with a key — the shape prod is in.
  await db.collection('platform_config').doc('singleton').set(
    {
      smsGatewayKeys: JSON.stringify({
        provider: 'BMS',
        isEnabled: true,
        // Encrypted at rest, exactly as the console writes it — getSmsConfigRaw
        // decrypts on read, and a plaintext seed makes the whole gateway look
        // unconfigured.
        bmsApiKey: encrypt('emulator-fake-key'),
        bmsSenderId: 'SomethingElse',
        hubtelSenderId: 'hirobase',
      }),
    },
    { merge: true },
  );
  await db.collection('platform_config').doc('grace_sms').set({
    enabled: true,
    senderId: 'hirobase',
    cadenceDays: 3,
    updatedAt: FieldValue.serverTimestamp(),
  });

  const mk = async (
    id: string,
    name: string,
    b: Record<string, unknown> | null,
    phone: string | null,
  ) => {
    await db.collection('tenants').doc(id).set({
      name,
      slug: id,
      status: 'TRIAL',
      ownerEmail: `${id}@example.com`,
      phone,
      ...(b ? { billing: b } : {}),
    });
  };

  // Lapsed 1 day ago, 15 days of grace: squarely inside the window.
  await mk(IN_GRACE, 'Grace Store', billing({ mode: 'TRIAL', expiresAtMs: nowMs - DAY, graceDays: 15 }), '0244000001');
  // Still paid up.
  await mk(CURRENT, 'Current Store', billing({ mode: 'SUBSCRIPTION', expiresAtMs: nowMs + 30 * DAY, graceDays: 7 }), '0244000002');
  // Lapsed 20 days ago with 7 days grace: already blocked.
  await mk(BLOCKED, 'Blocked Store', billing({ mode: 'TRIAL', expiresAtMs: nowMs - 20 * DAY, graceDays: 7 }), '0244000003');
  // In grace, but nobody ever recorded a number.
  await mk(NO_PHONE, 'No Phone Store', billing({ mode: 'TRIAL', expiresAtMs: nowMs - DAY, graceDays: 15 }), null);
  // In grace, but no renewal price — the link would dead-end at checkout.
  await mk(NO_PRICE, 'No Price Store', billing({ mode: 'TRIAL', expiresAtMs: nowMs - DAY, graceDays: 15, priceCents: null }), '0244000005');

  // The shape EVERY live store turned out to have: nothing on the platform's
  // own tenant record, the real number in the shop's own Store information, and
  // a malformed one on the owner's user doc. Reported as "no phone number on
  // file" until settings/store was added to the lookup.
  await mk(SETTINGS_PHONE, 'Settings Phone Store', billing({ mode: 'TRIAL', expiresAtMs: nowMs - DAY, graceDays: 15 }), null);
  await db.collection('tenants').doc(SETTINGS_PHONE).collection('settings').doc('store').set({
    phone: '025 794 6524', // spaces and all, exactly as a shop types it
  });
  await db.collection('tenants').doc(SETTINGS_PHONE).collection('users').doc('u1').set({
    role: 'OWNER', email: 'owner@example.com', isActive: true,
    phone: '05460448769', // one digit too many — must NOT win over the good one
  });
}

async function cleanup() {
  const db = appDb();
  for (const id of ALL) {
    await db.collection('tenants').doc(id).delete().catch(() => {});
    await db.collection('subscription_sms_state').doc(id).delete().catch(() => {});
    await db.collection('tenants').doc(id).collection('settings').doc('store').delete().catch(() => {});
    for (const u of (await db.collection('tenants').doc(id).collection('users').get()).docs) {
      await u.ref.delete().catch(() => {});
    }
    await db.collection('renewal_link_index').doc(id).delete().catch(() => {});
  }
  for (const col of ['subscription_sms_log', 'renewal_links']) {
    const docs = await db.collection(col).get();
    await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));
  }
  await db.collection('platform_config').doc('grace_sms').delete().catch(() => {});
}

const logsFor = async (tenantId: string) =>
  (await appDb().collection('subscription_sms_log').where('tenantId', '==', tenantId).get()).docs.map(
    (d) => d.data() as Record<string, any>,
  );

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }

  const now = Date.UTC(2026, 8, 10, 9, 0, 0); // 2026-09-10T09:00Z
  await cleanup();
  await seed(now);

  // ---------------------------------------------------------------- pure math
  console.log('\n▶ the window is grace, both ends');
  {
    const inGrace = billing({ mode: 'TRIAL', expiresAtMs: now - DAY, graceDays: 15 });
    const current = billing({ mode: 'TRIAL', expiresAtMs: now + 5 * DAY, graceDays: 15 });
    const blocked = billing({ mode: 'TRIAL', expiresAtMs: now - 20 * DAY, graceDays: 7 });

    eq('a store still paid up is not due', decideGraceReminder(current, EMPTY_REMINDER_STATE, now).due, false);
    eq('  ...and says why', decideGraceReminder(current, EMPTY_REMINDER_STATE, now).skipReason, 'not_expired');
    eq('a blocked store is not due', decideGraceReminder(blocked, EMPTY_REMINDER_STATE, now).due, false);
    eq('  ...and says why', decideGraceReminder(blocked, EMPTY_REMINDER_STATE, now).skipReason, 'already_blocked');
    eq('a store in grace is due', decideGraceReminder(inGrace, EMPTY_REMINDER_STATE, now).due, true);
    eq('  ...as the FIRST of the cycle', decideGraceReminder(inGrace, EMPTY_REMINDER_STATE, now).kind, 'FIRST');
    eq('an unconfigured store is never due', decideGraceReminder(null, EMPTY_REMINDER_STATE, now).due, false);
  }

  console.log('\n▶ cadence runs from the last SUCCESSFUL send');
  {
    const b = billing({ mode: 'TRIAL', expiresAtMs: now - 10 * DAY, graceDays: 30 });
    const cycleKey = now - 10 * DAY;
    const sentAgo = (days: number): GraceReminderState => ({
      ...EMPTY_REMINDER_STATE,
      cycleKey,
      lastSentAtMs: now - days * DAY,
    });
    eq('1 day after a send: not due', decideGraceReminder(b, sentAgo(1), now, 3).due, false);
    eq('2 days after a send: not due', decideGraceReminder(b, sentAgo(2), now, 3).due, false);
    eq('3 days after a send: due', decideGraceReminder(b, sentAgo(3), now, 3).due, true);
    eq('  ...as CADENCE', decideGraceReminder(b, sentAgo(3), now, 3).kind, 'CADENCE');
    eq('4 days after a send: still due (a missed run catches up)', decideGraceReminder(b, sentAgo(4), now, 3).due, true);
    eq('a state row from a PREVIOUS lapse is ignored', decideGraceReminder(b, { ...sentAgo(1), cycleKey: 1 }, now, 3).kind, 'FIRST');
    eq('already attempted today: not due', decideGraceReminder(b, { ...sentAgo(9), lastAttemptDay: '2026-09-10' }, now, 3).skipReason, 'sent_today');
  }

  console.log('\n▶ the final day sends once, whatever the cadence says');
  {
    // Grace ends at the end of 2026-09-10 — today.
    const b = billing({ mode: 'TRIAL', expiresAtMs: Date.UTC(2026, 8, 3, 23, 59, 59, 999), graceDays: 7 });
    const cycleKey = Date.UTC(2026, 8, 3, 23, 59, 59, 999);
    const yesterday: GraceReminderState = {
      ...EMPTY_REMINDER_STATE,
      cycleKey,
      lastSentAtMs: now - DAY,
    };
    const d = decideGraceReminder(b, yesterday, now, 3);
    eq('is recognised as the final day', d.isFinalDay, true);
    eq('sends even though a message went out yesterday', d.due, true);
    eq('  ...labelled FINAL', d.kind, 'FINAL');
    eq('says "0 days left" on the final day', d.daysUntilBlocked, 0);
    const after = decideGraceReminder(b, { ...yesterday, finalSent: true }, now, 3);
    eq('and never repeats the final message', after.due, false);
  }

  // -------------------------------------------------------------- the sweep
  console.log('\n▶ the sweep');
  sent.length = 0;
  const summary = await graceReminderService.sweep(now);
  // Two reachable stores are in grace: one with a number on the tenant record,
  // one whose number is only in its own Store information.
  eq('both reachable stores were texted', sent.length, 2);
  const toGrace = sent.find((m) => m.to === '+233244000001');
  check('  ...including the one in grace', toGrace != null);
  eq('  ...from the configured sender, NOT the gateway default', toGrace?.sender, 'hirobase');
  check('  ...with the payment link in it', /\/renew\/[A-Za-z0-9_-]{8,}/.test(toGrace?.content ?? ''), toGrace?.content);
  check('  ...naming the store', (toGrace?.content ?? '').includes('Grace Store'));
  eq('summary counts the sends', summary.sent, 2);

  console.log('\n▶ a store in grace that gets nothing says WHY, in the log');
  {
    const noPhone = await logsFor(NO_PHONE);
    eq('no phone: one SKIPPED row', noPhone.length, 1);
    eq('  ...with the reason', noPhone[0]?.reason, 'no_phone_number');
    const noPrice = await logsFor(NO_PRICE);
    eq('no renewal price: one SKIPPED row', noPrice.length, 1);
    eq('  ...with the reason', noPrice[0]?.reason, 'no_renewal_price');
    eq('a healthy store writes no row at all', (await logsFor(CURRENT)).length, 0);
    eq('a blocked store writes no row at all', (await logsFor(BLOCKED)).length, 0);

    // A repeated non-event is what makes a log unreadable: five clicks of "Run
    // now" must leave ONE "no phone number" row for the day, not five.
    await graceReminderService.runForTenant(NO_PHONE, { force: true, trigger: 'MANUAL', nowMs: now });
    await graceReminderService.runForTenant(NO_PHONE, { force: true, trigger: 'MANUAL', nowMs: now });
    eq('re-running does not stack identical skip rows', (await logsFor(NO_PHONE)).length, 1);
    // ...but a NEW day is a new row, so the trail still shows we kept trying.
    await graceReminderService.runForTenant(NO_PHONE, { force: true, trigger: 'MANUAL', nowMs: now + DAY });
    eq('a new day does write a new one', (await logsFor(NO_PHONE)).length, 2);
  }

  console.log('\n▶ one message per store per day, whatever races');
  {
    sent.length = 0;
    await graceReminderService.sweep(now);
    eq('re-running the sweep the same day sends nothing', sent.length, 0);
    const forced = await graceReminderService.runForTenant(IN_GRACE, { force: true, trigger: 'MANUAL', nowMs: now });
    eq('even a manual "Send now" is held by the day claim', forced.status, 'SKIPPED');
    eq('  ...and says so', forced.reason, 'sent_today');
    eq('still exactly one SENT row', (await logsFor(IN_GRACE)).filter((r) => r.status === 'SENT').length, 1);
  }

  console.log('\n▶ a failed send does not burn the slot');
  {
    sent.length = 0;
    const tomorrow = now + DAY;
    nextSendFails = true;
    const failed = await graceReminderService.runForTenant(IN_GRACE, { force: true, trigger: 'MANUAL', nowMs: tomorrow });
    eq('the failure is reported', failed.status, 'FAILED');
    eq('  ...and logged', (await logsFor(IN_GRACE)).filter((r) => r.status === 'FAILED').length, 1);
    // The retry is what matters: a provider outage must not cost the reminder.
    const retry = await graceReminderService.runForTenant(IN_GRACE, { force: true, trigger: 'MANUAL', nowMs: tomorrow });
    eq('the same day can be retried after a failure', retry.status, 'SENT');
    eq('  ...and it really went out', sent.length, 1);
  }

  console.log('\n▶ the cadence clock ignores the failure');
  {
    const state = await graceReminderService.readState(IN_GRACE);
    const b = billing({ mode: 'TRIAL', expiresAtMs: now - DAY, graceDays: 15 });
    // 2 days after the successful retry — not yet 3.
    eq('2 days later: not due', decideGraceReminder(b, state, now + 3 * DAY, 3).due, false);
    eq('3 days later: due', decideGraceReminder(b, state, now + 4 * DAY, 3).due, true);
  }

  console.log('\n▶ the message itself');
  {
    const cfg = await graceReminderService.getConfig();
    eq('defaults to the hirobase sender', cfg.senderId, 'hirobase');
    eq('defaults to every 3 days', cfg.cadenceDays, 3);
    const rendered = renderTemplate(cfg.template, {
      store: 'Grace Store', plan: 'trial', expiry: '09 Sep', graceEnds: '24 Sep',
      daysLeft: '14', amount: 'GHS 150.00', link: 'https://sheez-app.web.app/renew/abcdefghijkl',
    });
    const parts = calculateSmsParts(rendered);
    // A "₵" (or a curly quote, or an emoji) re-encodes the WHOLE message as
    // UCS-2 and cuts the per-part budget from 160 characters to 70 — silently
    // tripling the cost of every reminder we will ever send.
    eq('the default message is GSM-7', parts.encoding, 'GSM-7');
    check('the default message fits in 2 parts', parts.parts <= 2, `${parts.parts} parts, ${rendered.length} chars`);

    // A template with no link is a message the owner cannot act on.
    let threw = false;
    try {
      await graceReminderService.updateConfig({ template: 'Your account has lapsed.' }, 'test@example.com');
    } catch {
      threw = true;
    }
    check('a template without {link} is refused', threw);
  }

  console.log('\n▶ the number a shop actually filled in is the one we use');
  {
    // A store's number can live in four places and only ONE of them is the
    // field shops are ever prompted for. Reading only the platform's own
    // tenant record reported "no phone number on file" for every live store,
    // while the number sat on their Settings > Store information page.
    const hit = await graceReminderService.resolveRecipient(
      SETTINGS_PHONE,
      (await appDb().collection('tenants').doc(SETTINGS_PHONE).get()).data() as any,
    );
    eq('the store-information number is found', hit?.phone, '+233257946524');
    eq('  ...and the console can say where from', hit?.source, 'store information');

    // The owner's user doc carries a malformed number. A candidate that does
    // not normalise must fall THROUGH to the next source, never become the
    // answer — otherwise the good number loses to the typo.
    const users = await appDb().collection('tenants').doc(SETTINGS_PHONE).collection('users').get();
    eq('the malformed owner number is still on file', (users.docs[0].data() as any).phone, '05460448769');

    // The sweep above already texted it — that is the point. Read it back from
    // the log rather than sending again (the per-day claim would refuse, and
    // rightly).
    const rows = await logsFor(SETTINGS_PHONE);
    eq('so the store WAS texted by the sweep', rows.filter((r) => r.status === 'SENT').length, 1);
    eq('  ...on the good number', rows[0]?.phone, '+233257946524');
    eq('  ...and the log records where it came from', rows[0]?.recipientSource, 'store information');
  }

  console.log('\n▶ cancelling: a paused store is not chased');
  {
    sent.length = 0;
    const tomorrow = now + DAY;
    // "They said they will pay on Friday."
    await graceReminderService.setMute(
      IN_GRACE,
      { untilMs: tomorrow + 3 * DAY, reason: 'Paying by transfer on Friday' },
      'staff@example.com',
    );
    const paused = await graceReminderService.runForTenant(IN_GRACE, {
      force: true, trigger: 'MANUAL', nowMs: tomorrow,
    });
    eq('a paused store is skipped', paused.status, 'SKIPPED');
    eq('  ...and says it is muted', paused.reason, 'muted');
    // "Send now" must not quietly step over a silence someone chose.
    eq('  ...even under force', sent.length, 0);

    const state = await graceReminderService.readState(IN_GRACE);
    const b = billing({ mode: 'TRIAL', expiresAtMs: now - DAY, graceDays: 15 });
    eq('the console can say when it resumes',
      decideGraceReminder(b, state, tomorrow, 3).mutedUntilMs, tomorrow + 3 * DAY);
    eq('once the pause lapses it is due again',
      decideGraceReminder(b, state, tomorrow + 4 * DAY, 3).due, true);
  }

  console.log('\n▶ cancelling: a pause silences the FINAL day too');
  {
    // The one message that most protects the shop. Sending it anyway would make
    // "stop texting them" a control that lies, so the pause wins — and the
    // console says so in as many words.
    const expiresAtMs = Date.UTC(2026, 8, 3, 23, 59, 59, 999);
    const b = billing({ mode: 'TRIAL', expiresAtMs, graceDays: 7 });
    const muted: GraceReminderState = {
      ...EMPTY_REMINDER_STATE,
      cycleKey: expiresAtMs,
      mutedUntilMs: now + DAY,
      muteCycleKey: expiresAtMs,
    };
    const d = decideGraceReminder(b, muted, now, 3);
    eq('it really is the final day', d.isFinalDay, true);
    eq('and it still does not send', d.due, false);
    eq('  ...reported as muted, not as "not due"', d.skipReason, 'muted');
  }

  console.log('\n▶ cancelling: a pause cannot outlive the lapse it was granted for');
  {
    // A store paused in September must still be chased when it lapses again in
    // December — with nothing for anyone to remember to undo.
    const oldCycle = now - DAY;
    const stale: GraceReminderState = {
      ...EMPTY_REMINDER_STATE,
      mutedUntilMs: now + 999 * DAY,
      muteCycleKey: oldCycle,
    };
    const nextLapse = billing({ mode: 'SUBSCRIPTION', expiresAtMs: now - 2 * DAY, graceDays: 10 });
    eq('a pause from a previous lapse does not apply',
      decideGraceReminder(nextLapse, stale, now, 3).muted, false);
    eq('  ...so the new lapse is chased', decideGraceReminder(nextLapse, stale, now, 3).due, true);
  }

  console.log('\n▶ cancelling: an exclusion is standing, and survives a renewal');
  {
    sent.length = 0;
    await graceReminderService.setMute(NO_PRICE, { excluded: true, reason: 'Invoiced by hand' }, 'staff@example.com');
    const state = await graceReminderService.readState(NO_PRICE);
    eq('it is recorded as excluded', state.excluded, true);
    // Deliberately NOT cycle-scoped: a renewal must not quietly re-enrol a shop
    // that asked not to be texted.
    const anyLapse = billing({ mode: 'SUBSCRIPTION', expiresAtMs: now - 3 * DAY, graceDays: 20 });
    const d = decideGraceReminder(anyLapse, state, now, 3);
    eq('any lapse is skipped', d.due, false);
    eq('  ...as excluded, not as muted', d.skipReason, 'excluded');
    eq('  ...with no resume date, because there is none', d.mutedUntilMs, null);

    await graceReminderService.clearMute(NO_PRICE, 'staff@example.com');
    const cleared = await graceReminderService.readState(NO_PRICE);
    eq('lifting it clears both the exclusion...', cleared.excluded, false);
    eq('  ...and the pause', cleared.mutedUntilMs, null);
    eq('and the store is chased again', decideGraceReminder(anyLapse, cleared, now, 3).due, true);
  }

  console.log('\n▶ cancelling: a store with no billing line cannot be paused');
  {
    // A pause is pinned to the lapse it was granted for. With no billing line
    // there is no lapse to pin it to, so the mute would be written and then
    // silently never apply — refuse instead of pretending it worked.
    await appDb().collection('tenants').doc(NO_BILLING).set({
      name: 'No Billing Store', slug: NO_BILLING, status: 'TRIAL',
      ownerEmail: `${NO_BILLING}@example.com`, phone: '0244000009',
    });
    let refused = false;
    try {
      await graceReminderService.setMute(NO_BILLING, { forRestOfGrace: true }, 'staff@example.com');
    } catch {
      refused = true;
    }
    eq('pausing a store with no billing line is refused', refused, true);
    // ...but a STANDING exclusion is about the store, not about a lapse, so it
    // can be set at any time — including before the store has ever lapsed.
    await graceReminderService.setMute(NO_BILLING, { excluded: true }, 'staff@example.com');
    eq('excluding one is allowed', (await graceReminderService.readState(NO_BILLING)).excluded, true);
  }

  console.log('\n▶ reminders are OFF until someone turns them on');
  {
    await appDb().collection('platform_config').doc('grace_sms').set({ enabled: false }, { merge: true });
    sent.length = 0;
    const off = await graceReminderService.sweep(now + 10 * DAY);
    eq('a disabled sweep sends nothing', sent.length, 0);
    eq('  ...and says it is disabled', off.enabled, false);
  }

  (smsSender as any).send = realSend;
  await cleanup();
  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
