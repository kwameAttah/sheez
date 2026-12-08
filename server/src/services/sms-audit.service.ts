import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { SmsAuditAction } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';

interface AuditLogInput {
  action: SmsAuditAction;
  entityType: string;
  entityId?: string;
  details?: Record<string, unknown>;
  userId?: string;
  ipAddress?: string;
}

interface AuditLogDoc {
  action: SmsAuditAction;
  entityType: string;
  entityId: string | null;
  details: Record<string, unknown> | null;
  userId: string | null;
  ipAddress: string | null;
  createdAt: Timestamp;
}

function logs() {
  return getTenantRoot().collection('sms_audit_logs');
}
function users() {
  return getTenantRoot().collection('users');
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { name: string; email: string | null };
  return { id: doc.id, name: data.name, email: data.email };
}

export const smsAuditService = {
  async log(input: AuditLogInput) {
    const ref = logs().doc();
    await ref.set({
      action: input.action,
      entityType: input.entityType,
      entityId: input.entityId ?? null,
      details: input.details ?? null,
      userId: input.userId ?? null,
      ipAddress: input.ipAddress ?? null,
      createdAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return { id: ref.id, ...(after.data() as AuditLogDoc) };
  },

  async list(params: {
    page?: number;
    limit?: number;
    action?: SmsAuditAction;
    entityType?: string;
    startDate?: string;
    endDate?: string;
  }) {
    const { page = 1, limit = 50, action, entityType, startDate, endDate } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = logs();
    if (action) q = q.where('action', '==', action);
    if (entityType) q = q.where('entityType', '==', entityType);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as AuditLogDoc;
        const user = await userSnapshot(data.userId);
        return {
          id: d.id,
          action: data.action,
          entityType: data.entityType,
          entityId: data.entityId,
          details: data.details,
          userId: data.userId,
          user,
          ipAddress: data.ipAddress,
          createdAt: data.createdAt.toDate(),
        };
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },
};
