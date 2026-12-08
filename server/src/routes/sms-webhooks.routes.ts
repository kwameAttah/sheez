import { Router } from 'express';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { ghanaPhoneCandidates } from '../lib/phone.js';

const router = Router();

// Mobile-originated keywords that toggle SMS marketing consent.
const STOP_KEYWORDS = new Set(['STOP', 'UNSUBSCRIBE', 'CANCEL', 'END', 'QUIT', 'STOPALL', 'OPTOUT']);
const START_KEYWORDS = new Set(['START', 'UNSTOP', 'SUBSCRIBE', 'OPTIN']);

// Hubtel delivery report webhook — NO auth middleware (Hubtel calls it directly),
// so there is NO tenant context. SMS messages now live in Firestore under
// tenants/{tenantId}/sms_messages, so we locate the message by its provider id
// via a collection-group query and derive the tenant from the doc path.
// POST /api/webhooks/sms/delivery
router.post(
  '/delivery',
  asyncHandler(async (req, res) => {
    const { messageId, MessageId, status, Status } = req.body;

    const msgId = messageId || MessageId;
    const msgStatus = (status || Status || '').toString().toLowerCase();

    if (!msgId) {
      return res.status(400).json({ success: false, message: 'Missing messageId' });
    }

    const snap = await appDb()
      .collectionGroup('sms_messages')
      .where('providerMessageId', '==', msgId)
      .limit(1)
      .get();

    if (snap.empty) {
      // Message not found — might be from a different system.
      return res.status(200).json({ success: true, message: 'Acknowledged' });
    }

    const msgDoc = snap.docs[0];
    const msg = msgDoc.data() as { campaignId?: string | null };

    let newStatus: 'DELIVERED' | 'FAILED' | 'EXPIRED' | 'REJECTED' | undefined;
    if (msgStatus === 'delivered' || msgStatus === '1') {
      newStatus = 'DELIVERED';
    } else if (msgStatus === 'failed' || msgStatus === '-1') {
      newStatus = 'FAILED';
    } else if (msgStatus === 'expired') {
      newStatus = 'EXPIRED';
    } else if (msgStatus === 'rejected') {
      newStatus = 'REJECTED';
    }

    if (newStatus) {
      const patch: Record<string, unknown> = { status: newStatus };
      if (newStatus === 'DELIVERED') patch.deliveredAt = FieldValue.serverTimestamp();
      if (newStatus === 'FAILED' || newStatus === 'EXPIRED' || newStatus === 'REJECTED') {
        patch.failedAt = FieldValue.serverTimestamp();
      }
      await msgDoc.ref.set(patch, { merge: true });

      // tenants/{tenantId} doc ref (sms_messages → parent collection → tenant doc).
      const tenantRoot = msgDoc.ref.parent.parent;
      if (tenantRoot && msg.campaignId && newStatus === 'DELIVERED') {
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
    }

    res.status(200).json({ success: true, message: 'Delivery status updated' });
  }),
);

// Hubtel inbound (mobile-originated) SMS webhook — NO auth (Hubtel calls it
// directly), so NO tenant context. Detect STOP/START and toggle the matching
// customer(s) smsOptIn across every tenant the number is on file with (matched
// by phoneNormalized, which is strip-only, so we try all equivalent formats).
// Payload field names are taken defensively — TODO(confirm): verify against the
// live Hubtel 2-way callback once inbound is enabled on the sender id.
// POST /api/webhooks/sms/inbound
router.post(
  '/inbound',
  asyncHandler(async (req, res) => {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const from = String(
      b.from || b.From || b.mobile || b.Mobile || b.msisdn || b.Msisdn || b.sender || '',
    ).trim();
    const content = String(
      b.content || b.Content || b.message || b.Message || b.text || b.Text || '',
    ).trim();

    if (!from) return res.status(400).json({ success: false, message: 'Missing sender' });

    const firstWord = (content.split(/\s+/)[0] || '').toUpperCase();
    const isStop = STOP_KEYWORDS.has(firstWord);
    const isStart = START_KEYWORDS.has(firstWord);
    // Only act on explicit keywords; otherwise just acknowledge (200 = no retry).
    if (!isStop && !isStart) {
      return res.status(200).json({ success: true, message: 'Acknowledged' });
    }

    const candidates = ghanaPhoneCandidates(from).slice(0, 30);
    if (candidates.length === 0) {
      return res.status(200).json({ success: true, message: 'Acknowledged (unparseable sender)' });
    }

    const snap = await appDb()
      .collectionGroup('customers')
      .where('phoneNormalized', 'in', candidates)
      .get();

    const now = FieldValue.serverTimestamp();
    let updated = 0;
    for (const doc of snap.docs) {
      await doc.ref.set(
        isStop
          ? { smsOptIn: false, smsOptOutAt: now, updatedAt: now }
          : { smsOptIn: true, smsOptInAt: now, smsOptOutAt: null, updatedAt: now },
        { merge: true },
      );
      updated++;
    }

    res.status(200).json({
      success: true,
      data: { action: isStop ? 'OPT_OUT' : 'OPT_IN', updated },
    });
  }),
);

export default router;
