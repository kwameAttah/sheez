#!/usr/bin/env tsx
/**
 * Pure test for the WhatsApp inbox's parsing rules (src/lib/wa-chat.ts).
 * No emulator, no network:
 *
 *   cd server && npx tsx scripts/test-wa-chat.ts
 */
import {
  chatIdFromSerializedId,
  parseWaMessage,
  safeFilename,
  waChatDocId,
  waChatKind,
  waChatPhone,
  waMessageDocId,
  waPreview,
  waWebhookSecretOk,
} from '../src/lib/wa-chat.js';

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

console.log('\nChat ids');
check('a normal chat is a USER', waChatKind('233241234567@c.us') === 'USER');
check('a group is a GROUP', waChatKind('1203630@g.us') === 'GROUP');
check('status updates are BROADCAST', waChatKind('status@broadcast') === 'BROADCAST');
check('a privacy alias is a LID', waChatKind('99887766@lid') === 'LID');
check('a Ghana chat id gives the E.164 phone', waChatPhone('233241234567@c.us') === '+233241234567');
check('a foreign number is kept, with a plus', waChatPhone('447911123456@c.us') === '+447911123456');
check('a privacy alias has NO phone', waChatPhone('99887766@lid') === null);
check('a group has no phone', waChatPhone('1203630@g.us') === null);
check('chat doc id is the digits', waChatDocId('233241234567@c.us') === '233241234567');
check('a privacy alias cannot collide with a phone', waChatDocId('233241234567@lid') === 'lid_233241234567');
check('message doc id has no slash', !waMessageDocId('false_233@c.us_AB/CD+E=').includes('/'));
check(
  'chat id comes out of a serialized id',
  chatIdFromSerializedId('true_233241234567@c.us_3EB0ABC') === '233241234567@c.us',
);
check('…and a malformed id gives null', chatIdFromSerializedId('nonsense') === null);

console.log('\nParsing a message');
const text = parseWaMessage({
  event: 'message',
  instanceId: '33',
  data: {
    message: {
      id: { _serialized: 'false_233241234567@c.us_AAA' },
      from: '233241234567@c.us',
      to: '233500000000@c.us',
      body: 'Paid for Ama, class 4',
      type: 'chat',
      timestamp: 1794650000,
      fromMe: false,
      hasMedia: false,
      _data: { notifyName: 'Mrs Owusu' },
    },
    // The docs' own sample carries a media object on a plain text message.
    media: { mimetype: 'image/jpeg', data: '', filename: undefined },
  },
});
check('a text message parses', !!text && text.type === 'TEXT' && text.text === 'Paid for Ama, class 4');
check('the chat is the SENDER for an incoming message', text?.chatId === '233241234567@c.us');
check('seconds become milliseconds', text?.timestampMs === 1794650000 * 1000);
check('the WhatsApp name is read', text?.displayName === 'Mrs Owusu');
check('a media object on a text message is ignored', text?.media === null && text?.hasMedia === false);

const bytes = Buffer.from('fake-jpeg-bytes');
const image = parseWaMessage({
  event: 'message',
  instanceId: '33',
  data: {
    message: {
      id: { _serialized: 'false_233241234567@c.us_BBB' },
      from: '233241234567@c.us',
      body: '',
      type: 'image',
      timestamp: 1794650100,
      fromMe: false,
      hasMedia: true,
    },
    media: { mimetype: 'image/jpeg', data: bytes.toString('base64'), filename: 'slip.jpg' },
  },
});
check('an image parses with its bytes', image?.type === 'IMAGE' && image.media?.data?.equals(bytes) === true);
check('…and its filename', image?.media?.filename === 'slip.jpg');

const tooBig = parseWaMessage({
  event: 'message',
  data: {
    message: {
      id: { _serialized: 'false_233241234567@c.us_CCC' },
      from: '233241234567@c.us',
      type: 'document',
      timestamp: 1794650200,
      hasMedia: true,
    },
    media: { status: 'error', error: 'download_failed', detail: 'File too large' },
  },
});
check('a failed download keeps the message and says why', tooBig?.hasMedia === true && tooBig.media?.data === null && tooBig.media?.error === 'File too large');

const mine = parseWaMessage({
  event: 'message_create',
  data: {
    message: {
      id: { _serialized: 'true_233241234567@c.us_DDD' },
      from: '233500000000@c.us',
      to: '233241234567@c.us',
      body: 'Thank you',
      type: 'chat',
      timestamp: 1794650300,
      fromMe: true,
    },
  },
});
check('for our own message the chat is the RECIPIENT', mine?.fromMe === true && mine.chatId === '233241234567@c.us');
check('a payload with no id is refused', parseWaMessage({ event: 'message', data: { message: { from: 'x@c.us' } } }) === null);
check('an empty payload is refused', parseWaMessage({}) === null);

console.log('\nPreviews and filenames');
check('text previews itself', waPreview('TEXT', '  hello   there ') === 'hello there');
check('a photo with no caption says Photo', waPreview('IMAGE', '') === 'Photo');
check('a long preview is cut', waPreview('TEXT', 'x'.repeat(300)).length === 140);
check('a missing filename gets one from the type', safeFilename(null, 'application/pdf') === 'file.pdf');
check('a filename cannot climb out of its folder', !safeFilename('../../etc/passwd.jpg', 'image/jpeg').includes('/'));

console.log('\nWebhook secret');
const SECRET = 'a-long-random-secret-value';
check('the right secret passes', waWebhookSecretOk(SECRET, SECRET));
check('a wrong secret fails', !waWebhookSecretOk('nope', SECRET));
check('an unconfigured secret accepts NOTHING', !waWebhookSecretOk(SECRET, undefined) && !waWebhookSecretOk('', ''));
check('a secret too short to be one accepts nothing', !waWebhookSecretOk('short', 'short'));
check('either of two rotating secrets passes', waWebhookSecretOk(SECRET, `old-secret-value-12345, ${SECRET}`));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
