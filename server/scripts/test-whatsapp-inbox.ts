#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the WHATSAPP INBOX.
 *
 * Pins:
 *   - OFF BY DEFAULT: a store without the feature stores nothing
 *   - the legacy webhook address (no secret) never writes to the inbox, a wrong
 *     secret is 401, the right secret stores
 *   - an incoming message is stored once, however often waapi replays it
 *   - attachments are private: never in a DTO, only readable through readMedia
 *   - groups and status updates are ignored
 *   - the sender is matched to a customer by phone; a privacy alias (@lid) is not
 *   - a reply is charged once, logged, and refunded when WhatsApp refuses it
 *   - our own echo (message_create) never becomes a second message
 *   - delivery receipts only ever move a status forward
 *   - one store can never see another store's chats
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-whatsapp-inbox.ts'
 */
process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';
const SECRET = 'emulator-webhook-secret-123456';
process.env.WAAPI_WEBHOOK_SECRET = SECRET;

import express from 'express';
import type { AddressInfo } from 'net';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { encrypt } from '../src/lib/encryption.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { customerService } from '../src/services/customer.service.js';
import { waapiService } from '../src/services/waapi.service.js';
import {
  setInboxStorageForTests,
  whatsappInboxService,
} from '../src/services/whatsapp-inbox.service.js';
import waapiWebhooksRoutes from '../src/routes/waapi-webhooks.routes.js';

const ON = 'test-wa-inbox-on';
const OFF = 'test-wa-inbox-off';
const FEATURE_ID = 'test-feature-whatsapp-inbox';
const ACTOR = { id: 'user-1', name: 'Akosua' };
const PARENT = '233241234567@c.us';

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

const inTenant = <T>(tenantId: string, fn: () => Promise<T>) =>
  tenantStorage.run({ tenantId, tenantSlug: '' }, fn);

// ── Fakes: storage and the gateway ──────────────────────────────────────────
const files = new Map<string, Buffer>();
setInboxStorageForTests({
  async save(path, data) {
    files.set(path, data);
  },
  async read(path) {
    const f = files.get(path);
    if (!f) throw new Error('missing');
    return f;
  },
});

const sent: Array<{ chatId: string; message?: string; mediaName?: string }> = [];
let nextSend: { success: boolean; messageId?: string; errorMessage?: string } | null = null;
let seq = 0;
(waapiService as any).sendToChat = async (i: any) => {
  sent.push({ chatId: i.chatId, message: i.message });
  const r = nextSend ?? { success: true, messageId: `true_${i.chatId}_OUT${++seq}` };
  nextSend = null;
  return r;
};
(waapiService as any).sendMedia = async (i: any) => {
  sent.push({ chatId: i.chatId, mediaName: i.mediaName });
  return { success: true, messageId: `true_${i.chatId}_MEDIA${++seq}` };
};

let n = 0;
function incoming(over: Record<string, any> = {}, media?: Record<string, any>) {
  const id = over.id ?? `false_${over.from ?? PARENT}_IN${++n}`;
  return {
    event: over.event ?? 'message',
    instanceId: over.instanceId ?? 'inst-on',
    data: {
      message: {
        id: { _serialized: id },
        from: over.from ?? PARENT,
        to: over.to ?? '233500000000@c.us',
        body: over.body ?? 'Hello',
        type: over.type ?? 'chat',
        timestamp: over.timestamp ?? Math.floor(Date.now() / 1000),
        fromMe: over.fromMe ?? false,
        hasMedia: !!media,
        _data: { notifyName: over.name ?? 'Mrs Owusu' },
      },
      ...(media ? { media } : {}),
    },
  };
}

async function seed() {
  const db = appDb();
  await db.collection('platform_features').doc(FEATURE_ID).set({
    key: 'whatsapp_inbox',
    name: 'WhatsApp inbox',
    description: 'test',
    group: 'MARKETING',
    isDefault: false, // exactly what ensure-whatsapp-inbox-feature.ts writes
    sortOrder: 76,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  // ON has the override platform staff write; OFF has nothing at all.
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).set({
    tenantId: ON,
    platformFeatureId: FEATURE_ID,
    enabled: true,
    enabledBy: 'TEST',
    updatedAt: FieldValue.serverTimestamp(),
  });
  await db.collection('platform_config').doc('singleton').set(
    { waapiConfig: JSON.stringify({ isEnabled: true, apiToken: encrypt('tok'), resellPrice: 0.1, baseCost: 0 }) },
    { merge: true },
  );
  for (const [tenant, instance] of [[ON, 'inst-on'], [OFF, 'inst-off']] as const) {
    await db.collection('tenants').doc(tenant).set({ name: tenant, status: 'ACTIVE' }, { merge: true });
    await db.collection('tenants').doc(tenant).collection('sms_config').doc('config').set({
      whatsappEnabled: true,
      waapiInstanceId: instance,
      waapiStatus: 'CONNECTED',
      waapiConnectedNumber: '233500000000',
    });
    await db.collection('tenants').doc(tenant).collection('sms_wallet').doc('wallet').set({
      balanceCents: 100,
      totalTopUpsCents: 100,
      totalSpentCents: 0,
      totalMessages: 0,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
  }
}

async function wipe() {
  const db = appDb();
  for (const t of [ON, OFF]) await db.recursiveDelete(db.collection('tenants').doc(t));
  await db.collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).delete().catch(() => {});
}

const walletCents = async (t: string) =>
  ((await appDb().collection('tenants').doc(t).collection('sms_wallet').doc('wallet').get()).data() as any)
    .balanceCents as number;
const chatsOf = (t: string) => inTenant(t, () => whatsappInboxService.listChats());
const messages = (chat = '233241234567') => inTenant(ON, () => whatsappInboxService.listMessages(chat));

async function run() {
  // ── Off by default ───────────────────────────────────────────────────────
  console.log('\nOff by default');
  check(
    'a store without the feature stores nothing',
    (await whatsappInboxService.ingestWebhook('inst-off', incoming({ instanceId: 'inst-off' }))) === 'feature_off',
  );
  check('…and has no conversations', (await chatsOf(OFF)).items.length === 0);
  check(
    'an instance no store owns is not guessed at',
    (await whatsappInboxService.ingestWebhook('inst-nobody', incoming())) === 'unknown_instance',
  );

  // ── The webhook address ──────────────────────────────────────────────────
  console.log('\nThe webhook address');
  const app = express();
  app.use(express.json({ limit: '10mb' }));
  app.use('/hook', waapiWebhooksRoutes);
  const server = app.listen(0);
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}/hook`;
  const post = (path: string, body: unknown) =>
    fetch(base + path, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
    });

  const legacy = await post('', incoming({ body: 'via the old address' }));
  check('the legacy address still answers 200', legacy.status === 200);
  check('…but never writes to the inbox', (await chatsOf(ON)).items.length === 0);
  check('a wrong secret is 401', (await post('/not-the-secret', incoming())).status === 401);
  check('…and stores nothing', (await chatsOf(ON)).items.length === 0);
  const good = await post(`/${SECRET}`, incoming({ body: 'Paid for Ama, class 4', id: 'false_233241234567@c.us_FIRST' }));
  check('the right secret is 200', good.status === 200);

  // ── Receiving ────────────────────────────────────────────────────────────
  console.log('\nReceiving');
  let list = await chatsOf(ON);
  check('the message opened one conversation', list.items.length === 1);
  const chat = list.items[0];
  check('keyed by the sender, with an E.164 phone', chat?.id === '233241234567' && chat.phone === '+233241234567');
  check('it shows the WhatsApp name until we know better', chat?.title === 'Mrs Owusu');
  check('it is unread', chat?.unreadCount === 1 && chat.lastMessageText === 'Paid for Ama, class 4');

  await post(`/${SECRET}`, incoming({ body: 'Paid for Ama, class 4', id: 'false_233241234567@c.us_FIRST' }));
  list = await chatsOf(ON);
  check('a replay of the same message is stored ONCE', (await messages()).items.length === 1);
  check('…and does not count as unread twice', list.items[0].unreadCount === 1);

  const slip = Buffer.from('pretend this is a payment slip');
  await post(
    `/${SECRET}`,
    incoming({ type: 'image', body: '' }, { mimetype: 'image/jpeg', data: slip.toString('base64'), filename: 'slip.jpg' }),
  );
  let msgs = (await messages()).items;
  const img = msgs[msgs.length - 1];
  check('a photo arrives as an attachment', img.type === 'IMAGE' && img.media?.filename === 'slip.jpg');
  check('the storage path is NOT in what the app receives', !JSON.stringify(img).includes('wa-inbox/'));
  const got = await inTenant(ON, () => whatsappInboxService.readMedia('233241234567', img.id));
  check('the bytes come back through readMedia', got.buffer.equals(slip) && got.mimetype === 'image/jpeg');
  check('the file sits under an unguessable path', [...files.keys()].every((k) => /\/[0-9a-f]{32}-/.test(k)));
  check('the list preview says Photo', (await chatsOf(ON)).items[0].lastMessageText === 'Photo');

  await post(
    `/${SECRET}`,
    incoming({ type: 'document', body: '' }, { status: 'error', error: 'failed', detail: 'File too large' }),
  );
  msgs = (await messages()).items;
  check(
    'a file too big to receive is still a message, and says so',
    msgs[msgs.length - 1].media === null && msgs[msgs.length - 1].mediaError === 'File too large',
  );

  await post(`/${SECRET}`, incoming({ from: '120363000000@g.us', body: 'group chatter' }));
  await post(`/${SECRET}`, incoming({ from: 'status@broadcast', body: 'a status update' }));
  check('groups and status updates are ignored', (await chatsOf(ON)).items.length === 1);

  const before = (await chatsOf(ON)).items[0].lastMessageAt;
  await post(`/${SECRET}`, incoming({ body: 'an old message, delivered late', timestamp: 1500000000 }));
  check('a late message does not drag the preview backwards', (await chatsOf(ON)).items[0].lastMessageAt === before);

  // ── Who is this? ─────────────────────────────────────────────────────────
  console.log('\nWho is this?');
  let who = await inTenant(ON, () => whatsappInboxService.contact('233241234567'));
  check('an unknown number is not a customer', who.customer === null);
  // Stored the way a cashier types it — the lookup has to cross formats.
  await inTenant(ON, () => customerService.create({ name: 'Abena Owusu', phone: '0241234567' }));
  who = await inTenant(ON, () => whatsappInboxService.contact('233241234567'));
  check('the same number typed locally is found', who.customer?.name === 'Abena Owusu');
  check('the conversation now carries the customer name', (await chatsOf(ON)).items[0].title === 'Abena Owusu');

  await post(`/${SECRET}`, incoming({ from: '99887766@lid', body: 'hidden number', name: 'Kofi' }));
  const lid = (await chatsOf(ON)).items.find((c) => c.id === 'lid_99887766');
  check('a privacy alias opens a chat with NO phone', !!lid && lid.phone === null && lid.hasPhone === false);
  let refused = false;
  try {
    await inTenant(ON, () => whatsappInboxService.saveAsCustomer('lid_99887766', { name: 'Kofi' }));
  } catch (e: any) {
    refused = e.statusCode === 400;
  }
  check('…and cannot be saved as a customer without a number', refused);
  const saved = await inTenant(ON, () =>
    whatsappInboxService.saveAsCustomer('lid_99887766', { name: 'Kofi Boateng', phone: '0209998877' }),
  );
  check('…but can once staff enter it', saved.customer?.name === 'Kofi Boateng' && saved.chat.phone === '+233209998877');

  // ── Replying ─────────────────────────────────────────────────────────────
  console.log('\nReplying');
  const reply = await inTenant(ON, () => whatsappInboxService.sendText('233241234567', 'Thank you, received', ACTOR));
  check('a reply goes to the chat it came from', sent[sent.length - 1].chatId === PARENT);
  check('it is SENT, by the staff member', reply.status === 'SENT' && reply.sentByName === 'Akosua');
  check('it is charged once (GHS 0.10)', (await walletCents(ON)) === 90);
  check('answering clears the unread count', (await chatsOf(ON)).items.find((c) => c.id === '233241234567')!.unreadCount === 0);
  const log = await appDb().collection('tenants').doc(ON).collection('sms_messages').get();
  check('it is in the shared message log', log.size === 1 && log.docs[0].data().provider === 'WHATSAPP' && log.docs[0].data().status === 'SENT');

  const echoId = `true_${PARENT}_OUT${seq}`;
  const countBefore = (await messages()).items.length;
  await post(`/${SECRET}`, incoming({ event: 'message_create', fromMe: true, id: echoId, from: '233500000000@c.us', to: PARENT, body: 'Thank you, received' }));
  check("WhatsApp's echo of our reply is not a second message", (await messages()).items.length === countBefore);

  // The echo can beat the send's own answer: the reply has no id yet.
  nextSend = { success: true, messageId: undefined };
  await inTenant(ON, () => whatsappInboxService.sendText('233241234567', 'One more thing', ACTOR));
  const c2 = (await messages()).items.length;
  await post(`/${SECRET}`, incoming({ event: 'message_create', fromMe: true, id: `true_${PARENT}_LATE`, from: '233500000000@c.us', to: PARENT, body: 'One more thing' }));
  check('an echo that arrives before the id is known is matched, not duplicated', (await messages()).items.length === c2);

  await post(`/${SECRET}`, incoming({ event: 'message_create', fromMe: true, id: `true_${PARENT}_PHONE`, from: '233500000000@c.us', to: PARENT, body: 'typed on the shop phone' }));
  msgs = (await messages()).items;
  const fromPhone = msgs.find((m) => m.text === 'typed on the shop phone');
  check('a message typed on the shop phone shows in the thread', fromPhone?.direction === 'OUT' && fromPhone.viaPhone === true);
  check('…and is not charged', (await walletCents(ON)) === 80);

  nextSend = { success: false, errorMessage: 'number not on WhatsApp' };
  let threw = '';
  try {
    await inTenant(ON, () => whatsappInboxService.sendText('233241234567', 'will fail', ACTOR));
  } catch (e: any) {
    threw = e.message;
  }
  check('a refused send says why', threw.includes('number not on WhatsApp'));
  check('…is refunded', (await walletCents(ON)) === 80);
  msgs = (await messages()).items;
  check('…and stays in the thread as FAILED', msgs.find((m) => m.text === 'will fail')?.status === 'FAILED');

  const file = { buffer: Buffer.from('%PDF-statement'), mimetype: 'application/pdf', originalname: 'statement.pdf' };
  const doc = await inTenant(ON, () => whatsappInboxService.sendFile('233241234567', file, 'Your statement', ACTOR));
  check('a file can be sent with a caption', doc.type === 'DOCUMENT' && doc.media?.filename === 'statement.pdf' && sent[sent.length - 1].mediaName === 'statement.pdf');

  await appDb().collection('tenants').doc(ON).collection('sms_wallet').doc('wallet').update({ balanceCents: 5 });
  const sentBefore = sent.length;
  let low = 0;
  try {
    await inTenant(ON, () => whatsappInboxService.sendText('233241234567', 'no credit', ACTOR));
  } catch (e: any) {
    low = e.statusCode;
  }
  check('an empty wallet refuses before anything is sent', low === 400 && sent.length === sentBefore);

  // ── Delivery receipts ────────────────────────────────────────────────────
  console.log('\nDelivery receipts');
  const ack = (id: string, level: number) =>
    post(`/${SECRET}`, { event: 'message_ack', instanceId: 'inst-on', data: { message: { id: { _serialized: id } }, ack: level } });
  const statusOf = async (id: string) => (await messages()).items.find((m) => m.id === id)?.status;
  await ack(echoId, 3);
  check('a read receipt marks the reply READ', (await statusOf(reply.id)) === 'READ');
  await ack(echoId, 2);
  check('a late "delivered" never moves it backwards', (await statusOf(reply.id)) === 'READ');
  await post('', { event: 'message_ack', instanceId: 'inst-on', data: { message: { id: { _serialized: `true_${PARENT}_MEDIA${seq}` } }, ack: 3 } });
  check('a receipt on the legacy address does not touch the inbox', (await statusOf(doc.id)) === 'SENT');

  // ── Lists ────────────────────────────────────────────────────────────────
  console.log('\nLists');
  const byName = await inTenant(ON, () => whatsappInboxService.listChats({ q: 'abena' }));
  check('search finds a conversation by customer name', byName.items.length === 1 && byName.items[0].id === '233241234567');
  const byPhone = await inTenant(ON, () => whatsappInboxService.listChats({ q: '0241234' }));
  check('…and by a number typed the local way', byPhone.items.length === 1);
  // The privacy-alias chat above was never opened, so it is still unread.
  await inTenant(ON, () => whatsappInboxService.markRead('lid_99887766'));
  await post(`/${SECRET}`, incoming({ from: '233201112223@c.us', body: 'Do you deliver?', name: 'New Person' }));
  await post(`/${SECRET}`, incoming({ from: '233201112223@c.us', body: 'Hello?', name: 'New Person' }));
  const unread = await inTenant(ON, () => whatsappInboxService.unreadSummary());
  check('unread counts conversations, not messages', unread.unreadChats === 1);
  await inTenant(ON, () => whatsappInboxService.markRead('233201112223'));
  check('marking read clears it', (await inTenant(ON, () => whatsappInboxService.unreadSummary())).unreadChats === 0);
  const opened = await inTenant(ON, () => whatsappInboxService.openChatWithPhone('0241234567'));
  check('starting a chat with a known number reuses its conversation', opened.id === '233241234567');
  const fresh = await inTenant(ON, () => whatsappInboxService.openChatWithPhone('0277000111'));
  check('…and a new number opens an empty one that still lists', fresh.id === '233277000111' && (await chatsOf(ON)).items.some((c) => c.id === '233277000111'));

  // ── Isolation ────────────────────────────────────────────────────────────
  console.log('\nIsolation');
  check('another store sees none of this', (await chatsOf(OFF)).items.length === 0);
  let notFound = 0;
  try {
    await inTenant(OFF, () => whatsappInboxService.listMessages('233241234567'));
  } catch (e: any) {
    notFound = e.statusCode;
  }
  check("…and cannot open this store's conversation by id", notFound === 404);

  server.close();
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);
  await wipe();
  await seed();
  try {
    await run();
  } finally {
    await wipe();
  }
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
