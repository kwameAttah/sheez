import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { generateImpersonationToken } from '../../middleware/auth.js';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from './audit.service.js';

function tenants() {
  return appDb().collection('tenants');
}
function emailLookups() {
  return appDb().collection('tenant_email_lookups');
}
function sessions() {
  return appDb().collection('impersonation_sessions');
}
function superAdmins() {
  return appDb().collection('platform_super_admins');
}

async function tenantSnap(id: string) {
  const d = await tenants().doc(id).get();
  return d.exists ? { id, name: (d.data() as any).name, slug: (d.data() as any).slug } : null;
}
async function superAdminSnap(id: string) {
  const d = await superAdmins().doc(id).get();
  return d.exists ? { id, name: (d.data() as any).name, email: (d.data() as any).email } : null;
}

async function sessionDto(id: string, s: any) {
  const [tenant, superAdmin] = await Promise.all([tenantSnap(s.tenantId), superAdminSnap(s.superAdminId)]);
  return {
    id,
    superAdminId: s.superAdminId,
    tenantId: s.tenantId,
    tenantUserId: s.tenantUserId,
    reason: s.reason,
    startedAt: s.startedAt?.toDate?.() ?? null,
    endedAt: s.endedAt?.toDate?.() ?? null,
    ipAddress: s.ipAddress ?? null,
    tenant,
    superAdmin,
  };
}

export const impersonationService = {
  async start(
    superAdminId: string,
    tenantId: string,
    tenantUserId: string,
    reason: string,
    ipAddress?: string,
  ) {
    const tDoc = await tenants().doc(tenantId).get();
    if (!tDoc.exists) throw new AppError(404, 'Tenant not found');
    const tenant = tDoc.data() as any;
    if (tenant.status === 'ARCHIVED') {
      throw new AppError(400, 'Cannot impersonate users in an archived tenant');
    }

    // User must be in the tenant email lookup (single-field query + in-memory filter).
    const lookupSnap = await emailLookups().where('tenantId', '==', tenantId).get();
    const hasLookup = lookupSnap.docs.some((d) => {
      const l = d.data() as any;
      return l.userId === tenantUserId && l.isActive;
    });
    if (!hasLookup) throw new AppError(404, 'User not found in tenant');

    // User must exist + be active in the tenant's Firestore users.
    const userDoc = await tenants().doc(tenantId).collection('users').doc(tenantUserId).get();
    if (!userDoc.exists) throw new AppError(404, 'User not found in tenant database');
    const user = userDoc.data() as any;
    if (!user.isActive) throw new AppError(400, 'Cannot impersonate an inactive user');

    // No active session for this super admin.
    const activeSnap = await sessions().where('superAdminId', '==', superAdminId).get();
    if (activeSnap.docs.some((d) => (d.data() as any).endedAt == null)) {
      throw new AppError(400, 'You already have an active impersonation session. End it first.');
    }

    const ref = await sessions().add({
      superAdminId,
      tenantId,
      tenantUserId,
      reason,
      ipAddress: ipAddress ?? null,
      startedAt: FieldValue.serverTimestamp(),
      endedAt: null,
    });

    // Mint a Firebase custom token (the legacy JWT path was removed in the
    // Firebase-Auth migration). The client exchanges it via signInWithCustomToken.
    const token = await generateImpersonationToken(tenantUserId, {
      tenantId,
      tenantSlug: tenant.slug,
      role: user.role,
      superAdminId,
    });

    await auditService.log('IMPERSONATION', 'START', superAdminId, tenantId, undefined, {
      sessionId: ref.id,
      tenantUserId,
      userEmail: user.email,
      reason,
    }, ipAddress);

    return {
      session: await sessionDto(ref.id, (await ref.get()).data()),
      token,
      user: { id: tenantUserId, email: user.email, name: user.name, role: user.role },
      tenant: { id: tenantId, name: tenant.name, slug: tenant.slug },
    };
  },

  async end(sessionId: string, superAdminId?: string) {
    const ref = sessions().doc(sessionId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Impersonation session not found');
    const s = doc.data() as any;
    if (s.endedAt) throw new AppError(400, 'Impersonation session already ended');

    await ref.set({ endedAt: FieldValue.serverTimestamp() }, { merge: true });
    const updated = (await ref.get()).data() as any;

    const startedMs = s.startedAt?.toMillis?.() ?? 0;
    const endedMs = updated.endedAt?.toMillis?.() ?? Date.now();
    await auditService.log('IMPERSONATION', 'END', superAdminId ?? s.superAdminId, s.tenantId, undefined, {
      sessionId,
      duration: endedMs - startedMs,
    });

    return sessionDto(sessionId, updated);
  },

  async getActive() {
    const snap = await sessions().get();
    const active = snap.docs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .filter((r) => r.data.endedAt == null)
      .sort((a, b) => (b.data.startedAt?.toMillis?.() ?? 0) - (a.data.startedAt?.toMillis?.() ?? 0));
    return Promise.all(active.map((r) => sessionDto(r.id, r.data)));
  },
};
