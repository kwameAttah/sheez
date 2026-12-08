import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { auditService } from './super-admin/audit.service.js';
import { AuditCategory } from '../constants/enums.js';
import { isPlatformTenantData } from '../lib/platform-tenant.js';

/**
 * In-app support sessions ("act as a tenant") for SYSTEM_ADMIN operators.
 *
 * This is BOOKKEEPING, not enforcement: the actual override is the
 * x-acting-tenant header, honoured per-request in resolveActingTenant only for
 * a real SYSTEM_ADMIN session. These rows exist so every session has a reason,
 * a start/stop trail in the platform audit, and a history.
 *
 * Reuses the legacy `impersonation_sessions` collection (hirobase-admin's
 * custom-token flow) with a distinguishing shape: in-app rows carry
 * `actorUid`/`actorEmail` (Firebase identity) and `superAdminId: null`;
 * legacy rows are the inverse. `tenantUserId` is null here — the operator acts
 * as themselves (platform staff), never as a specific tenant user.
 */

// Support sessions are short-lived — the operator re-enters if they need
// longer (mirrors the reference portal's 1-hour impersonation cookie). Console
// picks are a working context, not an impersonation, so they last a shift.
const SUPPORT_TTL_MS = 60 * 60 * 1000; // 1h
const CONSOLE_TTL_MS = 8 * 60 * 60 * 1000; // 8h

export type SupportSessionMode = 'SUPPORT' | 'CONSOLE';

interface SupportSessionRow {
  actorUid: string;
  actorEmail: string | null;
  superAdminId: null;
  tenantId: string;
  tenantUserId: null;
  mode: SupportSessionMode;
  reason: string;
  ipAddress: string | null;
  startedAt?: Timestamp;
  endedAt?: Timestamp | null;
  expiresAt?: Timestamp;
}

function sessions() {
  return appDb().collection('impersonation_sessions');
}
function tenants() {
  return appDb().collection('tenants');
}

function dto(id: string, s: SupportSessionRow, tenant?: { name: string; slug: string } | null) {
  return {
    id,
    actorUid: s.actorUid,
    actorEmail: s.actorEmail,
    tenantId: s.tenantId,
    mode: s.mode,
    reason: s.reason,
    startedAt: s.startedAt?.toDate?.() ?? null,
    endedAt: s.endedAt?.toDate?.() ?? null,
    expiresAt: s.expiresAt?.toDate?.() ?? null,
    tenant: tenant ? { id: s.tenantId, name: tenant.name, slug: tenant.slug } : null,
  };
}

/** Active = not ended and not past its hard expiry. */
function isActive(s: SupportSessionRow, nowMs: number): boolean {
  if (s.endedAt) return false;
  const exp = s.expiresAt?.toMillis?.();
  return !exp || exp > nowMs;
}

export const supportSessionService = {
  async start(
    actor: { uid: string; email?: string | null },
    tenantId: string,
    reason: string,
    mode: SupportSessionMode,
    ipAddress?: string,
  ) {
    const tDoc = await tenants().doc(tenantId).get();
    if (!tDoc.exists) throw new AppError(404, 'Tenant not found');
    // The platform's own tenant is where operator logins live, not a store to
    // support. It is already absent from every console list; this closes the
    // hand-rolled request that would otherwise put an operator "inside" it.
    if (isPlatformTenantData(tDoc.data())) throw new AppError(404, 'Tenant not found');
    const tenant = tDoc.data() as { name: string; slug: string; status: string };

    // One active session per operator: starting a new one supersedes the old
    // (picking another tenant in the console shouldn't demand an explicit stop).
    const openSnap = await sessions().where('actorUid', '==', actor.uid).get();
    const nowMs = Date.now();
    await Promise.all(
      openSnap.docs
        .filter((d) => isActive(d.data() as SupportSessionRow, nowMs))
        .map((d) => d.ref.set({ endedAt: FieldValue.serverTimestamp() }, { merge: true })),
    );

    const row: SupportSessionRow = {
      actorUid: actor.uid,
      actorEmail: actor.email ?? null,
      superAdminId: null,
      tenantId,
      tenantUserId: null,
      mode,
      reason,
      ipAddress: ipAddress ?? null,
      endedAt: null,
    };
    const ref = await sessions().add({
      ...row,
      startedAt: FieldValue.serverTimestamp(),
      expiresAt: Timestamp.fromMillis(
        nowMs + (mode === 'SUPPORT' ? SUPPORT_TTL_MS : CONSOLE_TTL_MS),
      ),
    });

    auditService.logSystemEvent({
      category: AuditCategory.IMPERSONATION,
      action: 'START',
      actorId: actor.uid,
      actorEmail: actor.email ?? undefined,
      tenantId,
      newValue: { sessionId: ref.id, mode, reason, tenantSlug: tenant.slug, tenantStatus: tenant.status },
      ipAddress,
    });

    const saved = (await ref.get()).data() as SupportSessionRow;
    return dto(ref.id, saved, tenant);
  },

  async stop(actor: { uid: string; email?: string | null }, ipAddress?: string) {
    const snap = await sessions().where('actorUid', '==', actor.uid).get();
    const nowMs = Date.now();
    const open = snap.docs.filter((d) => isActive(d.data() as SupportSessionRow, nowMs));
    if (open.length === 0) return null; // idempotent: stopping nothing is fine

    let last: { id: string; row: SupportSessionRow } | null = null;
    for (const d of open) {
      await d.ref.set({ endedAt: FieldValue.serverTimestamp() }, { merge: true });
      const row = (await d.ref.get()).data() as SupportSessionRow;
      const startedMs = row.startedAt?.toMillis?.() ?? nowMs;
      const endedMs = row.endedAt?.toMillis?.() ?? nowMs;
      auditService.logSystemEvent({
        category: AuditCategory.IMPERSONATION,
        action: 'END',
        actorId: actor.uid,
        actorEmail: actor.email ?? undefined,
        tenantId: row.tenantId,
        newValue: { sessionId: d.id, mode: row.mode, durationMs: endedMs - startedMs },
        ipAddress,
      });
      last = { id: d.id, row };
    }
    if (!last) return null;
    const t = await tenants().doc(last.row.tenantId).get();
    return dto(last.id, last.row, t.exists ? (t.data() as { name: string; slug: string }) : null);
  },

  async status(actorUid: string) {
    const snap = await sessions().where('actorUid', '==', actorUid).get();
    const nowMs = Date.now();
    const open = snap.docs
      .filter((d) => isActive(d.data() as SupportSessionRow, nowMs))
      .sort(
        (a, b) =>
          ((b.data() as SupportSessionRow).startedAt?.toMillis?.() ?? 0) -
          ((a.data() as SupportSessionRow).startedAt?.toMillis?.() ?? 0),
      )[0];
    if (!open) return null;
    const row = open.data() as SupportSessionRow;
    const t = await tenants().doc(row.tenantId).get();
    return dto(open.id, row, t.exists ? (t.data() as { name: string; slug: string }) : null);
  },
};
