import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';

interface ListParams {
  page?: number;
  limit?: number;
  category?: string;
  superAdminId?: string;
  /** Matches the in-app SYSTEM_ADMIN actor (actorId or actorEmail substring). */
  actor?: string;
  tenantId?: string;
  startDate?: string;
  endDate?: string;
  action?: string;
  sortOrder?: 'asc' | 'desc';
}

interface AuditDoc {
  category: string;
  action: string;
  // Legacy hirobase-admin actor (platform_super_admins doc id) — null for rows
  // written by the in-app console.
  superAdminId: string | null;
  // In-app SYSTEM_ADMIN actor (Firebase uid + email) — null for legacy rows.
  actorId?: string | null;
  actorEmail?: string | null;
  tenantId: string | null;
  previousValue: unknown;
  newValue: unknown;
  ipAddress: string | null;
  userAgent?: string | null;
  createdAt: Timestamp;
}

/** Input for logSystemEvent — the never-throw, fire-and-forget platform logger. */
export interface SystemEventInput {
  category: string;
  action: string;
  actorId?: string;
  actorEmail?: string;
  /** Legacy super-admin actor, for callers still on that auth chain. */
  superAdminId?: string;
  tenantId?: string;
  previousValue?: unknown;
  newValue?: unknown;
  ipAddress?: string;
  userAgent?: string;
}

// Top-level platform collection (Admin-SDK only).
function auditLogs() {
  return appDb().collection('platform_audit_logs');
}
function tenants() {
  return appDb().collection('tenants');
}

// Firestore rejects `undefined`; strip it from arbitrary before/after payloads.
function stripUndefined<T>(value: T): T {
  if (Array.isArray(value)) return value.map(stripUndefined) as unknown as T;
  if (value && typeof value === 'object' && !(value instanceof Date)) {
    return Object.fromEntries(
      Object.entries(value as Record<string, unknown>)
        .filter(([, v]) => v !== undefined)
        .map(([k, v]) => [k, stripUndefined(v)]),
    ) as T;
  }
  return value;
}

// Cap how many recent logs we scan for in-memory filtering (avoids composite
// indexes). Generous for an early-stage platform; revisit with a query index
// if audit volume grows large.
const SCAN_LIMIT = 2000;

export const auditService = {
  async list(params: ListParams) {
    const {
      page = 1,
      limit = 50,
      category,
      superAdminId,
      actor,
      tenantId,
      startDate,
      endDate,
      action,
      sortOrder = 'desc',
    } = params;

    const snap = await auditLogs().orderBy('createdAt', 'desc').limit(SCAN_LIMIT).get();
    let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as AuditDoc }));

    if (category) rows = rows.filter((r) => r.data.category === category);
    if (superAdminId) rows = rows.filter((r) => r.data.superAdminId === superAdminId);
    if (actor) {
      const a = actor.toLowerCase();
      rows = rows.filter(
        (r) =>
          r.data.actorId === actor ||
          (r.data.actorEmail ?? '').toLowerCase().includes(a) ||
          r.data.superAdminId === actor,
      );
    }
    if (tenantId) rows = rows.filter((r) => r.data.tenantId === tenantId);
    if (action) {
      const a = action.toLowerCase();
      rows = rows.filter((r) => (r.data.action ?? '').toLowerCase().includes(a));
    }
    if (startDate) {
      const from = new Date(startDate).getTime();
      rows = rows.filter((r) => (r.data.createdAt?.toMillis() ?? 0) >= from);
    }
    if (endDate) {
      const to = new Date(endDate).getTime();
      rows = rows.filter((r) => (r.data.createdAt?.toMillis() ?? 0) <= to);
    }
    if (sortOrder === 'asc') rows.reverse();

    const total = rows.length;
    const skip = (page - 1) * limit;
    const pageRows = rows.slice(skip, skip + limit);

    // Enrich tenant + super-admin snapshots from Firestore. Batch by unique id.
    const tenantIds = [...new Set(pageRows.map((r) => r.data.tenantId).filter(Boolean))] as string[];
    const superAdminIds = [
      ...new Set(pageRows.map((r) => r.data.superAdminId).filter(Boolean)),
    ] as string[];

    const [tenantDocs, superAdminDocs] = await Promise.all([
      Promise.all(tenantIds.map((id) => tenants().doc(id).get())),
      Promise.all(superAdminIds.map((id) => appDb().collection('platform_super_admins').doc(id).get())),
    ]);

    const tenantMap = new Map<string, { id: string; name: string; slug: string }>();
    for (const d of tenantDocs) {
      if (d.exists) {
        const t = d.data() as { name: string; slug: string };
        tenantMap.set(d.id, { id: d.id, name: t.name, slug: t.slug });
      }
    }
    const superAdminMap = new Map(
      superAdminDocs
        .filter((d) => d.exists)
        .map((d) => [d.id, { id: d.id, name: (d.data() as any).name, email: (d.data() as any).email }]),
    );

    const logs = pageRows.map((r) => {
      const legacyActor = r.data.superAdminId
        ? superAdminMap.get(r.data.superAdminId) ?? null
        : null;
      return {
        id: r.id,
        category: r.data.category,
        action: r.data.action,
        superAdminId: r.data.superAdminId,
        actorId: r.data.actorId ?? null,
        actorEmail: r.data.actorEmail ?? null,
        tenantId: r.data.tenantId,
        previousValue: r.data.previousValue ?? null,
        newValue: r.data.newValue ?? null,
        ipAddress: r.data.ipAddress ?? null,
        createdAt: r.data.createdAt?.toDate?.() ?? null,
        superAdmin: legacyActor,
        // One field the viewer can always render, whichever auth chain wrote the row.
        actor: r.data.actorId
          ? { id: r.data.actorId, email: r.data.actorEmail ?? null }
          : legacyActor
            ? { id: legacyActor.id, email: legacyActor.email ?? null }
            : null,
        tenant: r.data.tenantId ? tenantMap.get(r.data.tenantId) ?? null : null,
      };
    });

    return {
      logs,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  /**
   * Best-effort platform audit write: fire-and-forget, NEVER throws, never
   * awaited — a logging failure must not break the action being logged. This is
   * the logger for the in-app System Console (actor = Firebase SYSTEM_ADMIN);
   * legacy hirobase-admin callers keep using the awaited `log()` below.
   */
  logSystemEvent(input: SystemEventInput): void {
    try {
      const ref = auditLogs().doc();
      void ref
        .set(
          stripUndefined({
            category: input.category,
            action: input.action,
            superAdminId: input.superAdminId ?? null,
            actorId: input.actorId ?? null,
            actorEmail: input.actorEmail ?? null,
            tenantId: input.tenantId ?? null,
            previousValue: input.previousValue ?? null,
            newValue: input.newValue ?? null,
            ipAddress: input.ipAddress ?? null,
            userAgent: input.userAgent ?? null,
            createdAt: FieldValue.serverTimestamp(),
          }),
        )
        .catch((err) => {
          console.error('[platform-audit] write failed:', err);
        });
    } catch (err) {
      // Even building the payload must never break the caller.
      console.error('[platform-audit] log failed:', err);
    }
  },

  async log(
    category: string,
    action: string,
    superAdminId?: string,
    tenantId?: string,
    previousValue?: any,
    newValue?: any,
    ipAddress?: string,
  ) {
    const ref = auditLogs().doc();
    await ref.set(
      stripUndefined({
        category,
        action,
        superAdminId: superAdminId ?? null,
        tenantId: tenantId ?? null,
        previousValue: previousValue ?? null,
        newValue: newValue ?? null,
        ipAddress: ipAddress ?? null,
        createdAt: FieldValue.serverTimestamp(),
      }),
    );
    return { id: ref.id };
  },
};
