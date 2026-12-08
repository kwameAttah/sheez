import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';

export interface AuditEntry {
  userId: string | null;
  userName: string | null;
  action: string; // e.g. CREATE, UPDATE, DELETE, VOID, LOGIN, VIEW
  category: string; // e.g. SALES, POS, SETTINGS, AUTH, NAVIGATION
  entityType?: string | null;
  entityId?: string | null;
  details?: Record<string, unknown> | null;
  ipAddress?: string | null;
}

interface ListParams {
  page?: number;
  limit?: number;
  userId?: string;
  action?: string;
  category?: string;
  startDate?: Date;
  endDate?: Date;
}

// Index-free cap: we order by createdAt (single field) and filter/paginate the
// most-recent window in memory, so no composite Firestore indexes are required.
const SCAN_CAP = 1000;

function auditCol(root?: FirebaseFirestore.DocumentReference) {
  return (root ?? getTenantRoot()).collection('audit_logs');
}

export const auditService = {
  /**
   * Write an audit entry. Best-effort — never throws (an audit failure must not
   * break the real request). Pass an explicit [root] when called outside the
   * request's tenant async-context (e.g. from a `res.on('finish')` handler).
   */
  async log(entry: AuditEntry, root?: FirebaseFirestore.DocumentReference): Promise<void> {
    try {
      await auditCol(root).add({
        userId: entry.userId ?? null,
        userName: entry.userName ?? null,
        action: entry.action,
        category: entry.category,
        entityType: entry.entityType ?? null,
        entityId: entry.entityId ?? null,
        details: entry.details ?? null,
        ipAddress: entry.ipAddress ?? null,
        createdAt: FieldValue.serverTimestamp(),
      });
    } catch {
      // best-effort
    }
  },

  async list(params: ListParams) {
    const page = Math.max(1, params.page ?? 1);
    const limit = Math.min(200, Math.max(1, params.limit ?? 50));

    const snap = await auditCol()
      .orderBy('createdAt', 'desc')
      .limit(SCAN_CAP)
      .get();

    let rows = snap.docs.map((d) => {
      const data = d.data();
      const createdAt =
        data.createdAt instanceof Timestamp ? data.createdAt.toDate() : null;
      return {
        id: d.id,
        userId: data.userId ?? null,
        userName: data.userName ?? null,
        action: data.action ?? '',
        category: data.category ?? '',
        entityType: data.entityType ?? null,
        entityId: data.entityId ?? null,
        details: data.details ?? null,
        ipAddress: data.ipAddress ?? null,
        createdAt,
      };
    });

    if (params.userId) rows = rows.filter((r) => r.userId === params.userId);
    if (params.category) rows = rows.filter((r) => r.category === params.category);
    if (params.action) rows = rows.filter((r) => r.action === params.action);
    if (params.startDate) {
      rows = rows.filter((r) => r.createdAt && r.createdAt >= params.startDate!);
    }
    if (params.endDate) {
      rows = rows.filter((r) => r.createdAt && r.createdAt <= params.endDate!);
    }

    const total = rows.length;
    const start = (page - 1) * limit;
    return {
      logs: rows.slice(start, start + limit),
      pagination: {
        page,
        limit,
        total,
        totalPages: Math.max(1, Math.ceil(total / limit)),
      },
    };
  },
};
