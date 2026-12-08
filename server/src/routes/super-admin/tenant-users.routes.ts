import { Router } from 'express';
import { z } from 'zod';
import jwt from 'jsonwebtoken';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { asyncHandler, AppError } from '../../middleware/errorHandler.js';
import { appDb } from '../../lib/firestore.js';
import { adminAuth, setUserClaims } from '../../lib/auth-helpers.js';
import { auditService } from '../../services/super-admin/audit.service.js';
import { config } from '../../config/env.js';

const router = Router();

const PASSWORD_RESET_AUDIENCE = 'sheez:password-reset';
const PASSWORD_RESET_TTL_SECONDS = 60 * 60; // 1 hour

const updateUserSchema = z.object({
  isActive: z.boolean().optional(),
  role: z.string().optional(),
  name: z.string().min(1).optional(),
  phone: z.string().optional(),
});

function usersCol(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId).collection('users');
}

async function resolveTenantRecord(tenantId: string) {
  const doc = await appDb().collection('tenants').doc(tenantId).get();
  if (!doc.exists) throw new AppError(404, 'Tenant not found');
  return { id: doc.id, slug: (doc.data() as any).slug as string };
}

// GET /super-admin/tenants/:tenantId/users
router.get(
  '/:tenantId/users',
  asyncHandler(async (req, res) => {
    await resolveTenantRecord(req.params.tenantId);
    const snap = await usersCol(req.params.tenantId).orderBy('createdAt', 'desc').get();
    const users = snap.docs.map((d) => {
      const u = d.data() as any;
      return {
        id: d.id,
        email: u.email,
        name: u.name,
        phone: u.phone ?? null,
        role: u.role,
        isActive: u.isActive,
        lastLoginAt: u.lastLoginAt?.toDate?.() ?? null,
        createdAt: u.createdAt?.toDate?.() ?? null,
      };
    });
    res.json({ success: true, data: users });
  }),
);

// PATCH /super-admin/tenants/:tenantId/users/:userId
router.patch(
  '/:tenantId/users/:userId',
  asyncHandler(async (req, res) => {
    const input = updateUserSchema.parse(req.body);
    if (Object.keys(input).length === 0) {
      throw new AppError(400, 'At least one editable field is required');
    }
    const tenantId = String(req.params.tenantId);
    const userId = String(req.params.userId);
    const tenantRec = await resolveTenantRecord(tenantId);

    const ref = usersCol(tenantId).doc(userId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'User not found in tenant database');
    const existing = doc.data() as any;

    // Firebase Auth side.
    const authUpdate: Record<string, unknown> = {};
    if (input.name) authUpdate.displayName = input.name;
    if (input.phone !== undefined) authUpdate.phoneNumber = input.phone || null;
    if (input.isActive !== undefined) authUpdate.disabled = !input.isActive;
    if (Object.keys(authUpdate).length) {
      await adminAuth().updateUser(userId, authUpdate).catch(() => {});
    }
    if (input.role !== undefined && input.role !== existing.role) {
      await setUserClaims(userId, { tenantId, tenantSlug: tenantRec.slug, role: input.role as any });
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.phone !== undefined) patch.phone = input.phone ?? null;
    if (input.role !== undefined) patch.role = input.role;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    await ref.set(patch, { merge: true });

    const after = (await ref.get()).data() as any;
    const updated = { id: userId, email: after.email, name: after.name, role: after.role, isActive: after.isActive };

    await auditService.log(
      'USER',
      input.isActive === false
        ? 'SUSPEND_TENANT_USER'
        : input.isActive === true
          ? 'REACTIVATE_TENANT_USER'
          : 'UPDATE_TENANT_USER',
      req.superAdmin!.id,
      tenantId,
      { previousIsActive: existing.isActive },
      { userId, ...input },
    );

    res.json({ success: true, data: updated });
  }),
);

// POST /super-admin/tenants/:tenantId/users/:userId/password-reset
// Signed, short-lived JWT the user redeems at the tenant app — super admin
// never sees a password.
router.post(
  '/:tenantId/users/:userId/password-reset',
  asyncHandler(async (req, res) => {
    const tenantId = String(req.params.tenantId);
    const userId = String(req.params.userId);
    const tenant = await resolveTenantRecord(tenantId);

    const doc = await usersCol(tenantId).doc(userId).get();
    if (!doc.exists) throw new AppError(404, 'User not found in tenant database');
    const user = { id: userId, email: (doc.data() as any).email as string };

    const expiresAt = new Date(Date.now() + PASSWORD_RESET_TTL_SECONDS * 1000);
    const token = jwt.sign(
      { sub: user.id, tenantId: tenant.id, email: user.email, purpose: 'password-reset' },
      config.jwtSecret,
      { expiresIn: PASSWORD_RESET_TTL_SECONDS, audience: PASSWORD_RESET_AUDIENCE },
    );

    const base = config.appUrl.replace(/\/$/, '');
    const link = base.includes('{slug}')
      ? `${base.replace('{slug}', tenant.slug)}/reset-password?token=${encodeURIComponent(token)}`
      : `${base}/reset-password?tenant=${encodeURIComponent(tenant.slug)}&token=${encodeURIComponent(token)}`;

    await auditService.log('USER', 'PASSWORD_RESET_LINK_ISSUED', req.superAdmin!.id, tenant.id, undefined, {
      userId: user.id,
      email: user.email,
      expiresAt: expiresAt.toISOString(),
    });

    res.json({
      success: true,
      data: { userId: user.id, email: user.email, link, expiresAt: expiresAt.toISOString() },
    });
  }),
);

// DELETE /super-admin/tenants/:tenantId/users/:userId — soft-delete + scrub auth.
router.delete(
  '/:tenantId/users/:userId',
  asyncHandler(async (req, res) => {
    const tenantId = String(req.params.tenantId);
    const userId = String(req.params.userId);
    const tenant = await resolveTenantRecord(tenantId);

    const ref = usersCol(tenantId).doc(userId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'User not found in tenant database');
    const existing = doc.data() as any;

    await adminAuth().updateUser(userId, { disabled: true }).catch(() => {});
    const scrubbed = `deleted+${userId}@deleted.local`;
    await ref.set(
      {
        isActive: false,
        email: scrubbed,
        emailLower: scrubbed,
        mustChangePassword: true,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    await auditService.log(
      'USER',
      'DELETE_TENANT_USER',
      req.superAdmin!.id,
      tenant.id,
      { email: existing.email, isActive: existing.isActive },
      { userId },
    );

    res.status(204).send();
  }),
);

// GET /super-admin/tenants/:tenantId/analytics — aggregates from Firestore.
router.get(
  '/:tenantId/analytics',
  asyncHandler(async (req, res) => {
    const tenantId = req.params.tenantId as string;
    const now = new Date();
    const thirtyDaysAgoTs = Timestamp.fromDate(new Date(now.getTime() - 30 * 24 * 60 * 60 * 1000));

    const tenantRoot = appDb().collection('tenants').doc(tenantId);

    const [salesAllSnap, sales30Snap, deliveriesAllSnap, deliveries30Agg, productsAgg] =
      await Promise.all([
        tenantRoot.collection('sales').where('isVoided', '==', false).get(),
        tenantRoot
          .collection('sales')
          .where('isVoided', '==', false)
          .where('createdAt', '>=', thirtyDaysAgoTs)
          .get()
          .catch(() => ({ docs: [] as FirebaseFirestore.QueryDocumentSnapshot[], size: 0 })),
        tenantRoot.collection('delivery_orders').limit(2000).get().catch(() => null),
        tenantRoot
          .collection('delivery_orders')
          .where('createdAt', '>=', thirtyDaysAgoTs)
          .count()
          .get()
          .catch(() => null),
        tenantRoot.collection('products').count().get().catch(() => null),
      ]);

    let totalCents = 0;
    for (const d of salesAllSnap.docs) totalCents += (d.data() as { totalCents?: number }).totalCents ?? 0;
    let last30Cents = 0;
    for (const d of sales30Snap.docs) last30Cents += (d.data() as { totalCents?: number }).totalCents ?? 0;

    const buyers = new Set<string>();
    for (const d of salesAllSnap.docs) {
      const data = d.data() as { customerPhone?: string; customerId?: string };
      const id = data.customerPhone ?? data.customerId;
      if (id) buyers.add(id);
    }
    if (deliveriesAllSnap) {
      for (const d of deliveriesAllSnap.docs) {
        const data = d.data() as { customerPhone?: string; customerId?: string };
        const id = data.customerPhone ?? data.customerId;
        if (id) buyers.add(id);
      }
    }

    res.json({
      success: true,
      data: {
        totalRevenue: totalCents / 100,
        totalOrders: salesAllSnap.size,
        last30DayRevenue: last30Cents / 100,
        last30DayOrders: sales30Snap.size,
        totalDeliveries: deliveriesAllSnap?.size ?? 0,
        last30DayDeliveries: deliveries30Agg?.data().count ?? 0,
        totalProducts: productsAgg?.data().count ?? 0,
        totalCustomers: buyers.size,
      },
    });
  }),
);

export default router;
