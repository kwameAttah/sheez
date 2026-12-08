import { Router } from 'express';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { ghanaPhoneCandidates } from '../lib/phone.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { whatsappInboxService } from '../services/whatsapp-inbox.service.js';
import { waEventName, waWebhookSecretOk } from '../lib/wa-chat.js';

const router = Router();

// Mobile-originated keywords that toggle marketing consent (shared with SMS).
const STOP_KEYWORDS = new Set(['STOP', 'UNSUBSCRIBE', 'CANCEL', 'END', 'QUIT', 'STOPALL', 'OPTOUT']);
const START_KEYWORDS = new Set(['START', 'UNSTOP', 'SUBSCRIBE', 'OPTIN']);

/**
 * waapi.app webhook — NO auth middleware (waapi calls it directly), so there is NO
 * tenant context. Everything is resolved context-lessly: messages by
 * `providerMessageId` via a collection-group query, instances by `waapiInstanceId`.
 *
 * waapi wraps events as `{ event, instanceId, data: {...} }` but field placement
 * has shifted across versions, so every field is pulled defensively.
 *
 * POST /api/webhooks/waapi            — legacy address, no secret
 * POST /api/webhooks/waapi/:secret    — the address a store is moved to when the
 *                                       WhatsApp inbox is switched on
 *
 * waapi signs nothing, so the only thing that can tell its call from anyone
 * else's is a secret in the URL (`WAAPI_WEBHOOK_SECRET`, comma-separated to
 * rotate). The legacy address keeps doing exactly what it always did — status,
 * delivery receipts, STOP/START — because those instances were configured by
 * hand in the waapi dashboard and must not break. But a customer's MESSAGES and
 * FILES are only ever stored when the call carried the secret: an address anyone
 * can post to must not be able to put words in a customer's mouth, or a fake
 * payment slip in front of an accountant. A wrong secret is a 401; an
 * unconfigured secret accepts nothing on the secret address.
 */

function pick(obj: any, ...paths: string[][]): any {
  for (const path of paths) {
    let cur = obj;
    let ok = true;
    for (const key of path) {
      if (cur == null) {
        ok = false;
        break;
      }
      cur = cur[key];
    }
    if (ok && cur !== undefined && cur !== null) return cur;
  }
  return undefined;
}

/** waapi message ack level → our message status. 2 = delivered, 3 = read. */
function ackToStatus(ack: number): 'DELIVERED' | 'READ' | null {
  if (ack >= 3) return 'READ';
  if (ack === 2) return 'DELIVERED';
  return null; // 0/1 = pending/sent — already reflected by the SENT row
}

router.post(
  ['/', '/:secret'],
  asyncHandler(async (req, res) => {
    const body = (req.body ?? {}) as Record<string, any>;
    const event = waEventName(body);
    const presented = typeof req.params.secret === 'string' ? req.params.secret : null;
    if (presented !== null && !waWebhookSecretOk(presented, process.env.WAAPI_WEBHOOK_SECRET)) {
      return res.status(401).json({ success: false, error: 'Unauthorized' });
    }
    // Only a call that carried the secret may write to the inbox.
    const trusted = presented !== null;
    const instanceId = String(
      pick(body, ['instanceId'], ['data', 'instanceId'], ['instance', 'id'], ['data', 'instance', 'id']) ?? '',
    );

    // ── Session lifecycle → cached connection status ──────────────────────────
    if (
      event.includes('ready') ||
      event.includes('authenticated') ||
      event.includes('qr') ||
      event.includes('disconnected') ||
      event.includes('auth_failure') ||
      event.includes('loading')
    ) {
      if (instanceId) {
        const connected = event.includes('ready') || event.includes('authenticated');
        const phone =
          pick(body, ['data', 'me', 'user'], ['data', 'phone'], ['data', 'wid'], ['me', 'user']) ?? undefined;
        await smsConfigService.applyWaapiStatusByInstanceId(instanceId, {
          connected,
          phone: phone != null ? String(phone) : undefined,
        });
      }
      return res.status(200).json({ success: true });
    }

    // ── Delivery / read acknowledgements ──────────────────────────────────────
    if (event.includes('ack')) {
      const messageId = String(
        pick(
          body,
          ['data', 'data', 'message', 'id', '_serialized'],
          ['data', 'message', 'id', '_serialized'],
          ['data', 'messageId'],
          ['messageId'],
          ['data', 'id', '_serialized'],
        ) ?? '',
      );
      const ackVal = Number(
        pick(body, ['data', 'ack'], ['data', 'data', 'ack'], ['data', 'message', 'ack'], ['ack']) ?? 0,
      );
      const newStatus = ackToStatus(ackVal);
      if (!messageId || !newStatus) return res.status(200).json({ success: true });

      // The inbox's own copy of the message (the ticks under a reply). Best
      // effort: the shared message log below is still updated either way.
      if (trusted && instanceId) {
        await whatsappInboxService
          .applyAck(instanceId, messageId, newStatus)
          .catch((e) => console.error('[waapi-webhook] inbox ack failed', { error: e?.message }));
      }

      const snap = await appDb()
        .collectionGroup('sms_messages')
        .where('providerMessageId', '==', messageId)
        .limit(1)
        .get();
      if (snap.empty) return res.status(200).json({ success: true });

      const msgDoc = snap.docs[0];
      const msg = msgDoc.data() as { campaignId?: string | null; status?: string };
      const already = msg.status === 'DELIVERED' || msg.status === 'READ';

      const patch: Record<string, unknown> = { status: newStatus };
      if (!already) patch.deliveredAt = FieldValue.serverTimestamp();
      if (newStatus === 'READ') patch.readAt = FieldValue.serverTimestamp();
      await msgDoc.ref.set(patch, { merge: true });

      // First time it reaches DELIVERED, bump the campaign + daily usage counters
      // (mirrors the Hubtel delivery webhook). READ after DELIVERED doesn't
      // double-count.
      const tenantRoot = msgDoc.ref.parent.parent;
      if (!already && tenantRoot && msg.campaignId) {
        await tenantRoot
          .collection('sms_campaigns')
          .doc(msg.campaignId)
          .set(
            { totalDelivered: FieldValue.increment(1), updatedAt: FieldValue.serverTimestamp() },
            { merge: true },
          );
        const today = new Date();
        today.setHours(0, 0, 0, 0);
        const dateKey = today.toISOString().slice(0, 10);
        await tenantRoot
          .collection('sms_usage_daily')
          .doc(dateKey)
          .set(
            { date: Timestamp.fromDate(today), dateKey, messagesDelivered: FieldValue.increment(1) },
            { merge: true },
          );
      }
      return res.status(200).json({ success: true });
    }

    // ── Inbound message → STOP/START opt-out (channel-agnostic consent) ────────
    if (event.includes('message')) {
      // Store it in the WhatsApp inbox first (a no-op unless the store has the
      // feature on). `message` is a customer writing in; `message_create` also
      // fires for what the shop typed on its own phone, which the inbox shows so
      // the thread stays whole. Never let a storage failure stop the STOP/START
      // handling below, and never answer non-2xx: waapi does not resend.
      if (trusted && instanceId && (event === 'message' || event === 'message_create')) {
        try {
          const outcome = await whatsappInboxService.ingestWebhook(instanceId, body);
          if (outcome === 'unknown_instance') {
            console.warn('[waapi-webhook] message for an instance no store owns', { instanceId });
          }
        } catch (e: any) {
          // ERROR on purpose: a message that failed to store is one a customer
          // sent and nobody will see. Never log the body — it is their message.
          console.error('[waapi-webhook] inbox ingest failed', { instanceId, error: e?.message });
        }
      }

      // Only act on messages FROM the customer, not our own outbound echoes.
      const fromMe = pick(body, ['data', 'data', 'fromMe'], ['data', 'fromMe'], ['fromMe']);
      if (fromMe === true) return res.status(200).json({ success: true });

      const from = String(
        pick(body, ['data', 'from'], ['data', 'data', 'from'], ['from']) ?? '',
      ).replace(/@c\.us$/i, '');
      const content = String(
        pick(body, ['data', 'body'], ['data', 'data', 'body'], ['body'], ['data', 'message']) ?? '',
      ).trim();
      if (!from) return res.status(200).json({ success: true });

      const firstWord = (content.split(/\s+/)[0] || '').toUpperCase();
      const isStop = STOP_KEYWORDS.has(firstWord);
      const isStart = START_KEYWORDS.has(firstWord);
      if (!isStop && !isStart) return res.status(200).json({ success: true });

      const candidates = ghanaPhoneCandidates(from).slice(0, 30);
      if (candidates.length === 0) return res.status(200).json({ success: true });

      const custSnap = await appDb()
        .collectionGroup('customers')
        .where('phoneNormalized', 'in', candidates)
        .get();
      const now = FieldValue.serverTimestamp();
      for (const doc of custSnap.docs) {
        await doc.ref.set(
          isStop
            ? { smsOptIn: false, smsOptOutAt: now, updatedAt: now }
            : { smsOptIn: true, smsOptInAt: now, smsOptOutAt: null, updatedAt: now },
          { merge: true },
        );
      }
      return res.status(200).json({ success: true, action: isStop ? 'OPT_OUT' : 'OPT_IN' });
    }

    // Unhandled event types are acknowledged so waapi doesn't retry.
    return res.status(200).json({ success: true });
  }),
);

export default router;
