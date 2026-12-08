import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { UserRole } from '../constants/enums.js';
import { adminAuth, setUserClaims, revokeUser } from '../lib/auth-helpers.js';
import { getTenantRoot, getTenantId, getTenantSlug, DEFAULT_BRANCH_ID } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateUserInput {
  email: string;
  password: string;
  name: string;
  phone?: string;
  role?: UserRole;
  branchIds?: string[];
  allBranches?: boolean;
}

export interface UpdateUserInput {
  email?: string;
  name?: string;
  phone?: string;
  role?: UserRole;
  isActive?: boolean;
  branchIds?: string[];
  allBranches?: boolean;
}

interface UserDoc {
  email: string;
  emailLower: string;
  name: string;
  nameLower: string;
  phone: string | null;
  role: UserRole;
  isActive: boolean;
  mustChangePassword: boolean;
  branchIds?: string[];
  allBranches?: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
  lastLoginAt: Timestamp | null;
}

function users() {
  return getTenantRoot().collection('users');
}

function shape(id: string, data: UserDoc) {
  return {
    id,
    email: data.email,
    name: data.name,
    phone: data.phone,
    role: data.role,
    isActive: data.isActive,
    mustChangePassword: data.mustChangePassword,
    branchIds: data.branchIds ?? [],
    allBranches:
      data.allBranches ??
      (data.role === UserRole.ADMIN ||
        data.role === UserRole.OWNER ||
        data.role === UserRole.SYSTEM_ADMIN),
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    lastLoginAt: data.lastLoginAt?.toDate() ?? null,
  };
}

async function findByEmail(email: string) {
  const snap = await users().where('emailLower', '==', email.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

/**
 * Translate firebase-admin Auth errors into clean AppErrors so the client sees
 * a useful message instead of a generic 500. Anything unrecognised is rethrown
 * unchanged (and ends up as a 500, which is the right behaviour for a true bug).
 */
function mapAuthError(err: unknown): never {
  const code = (err as { code?: string })?.code;
  switch (code) {
    case 'auth/email-already-exists':
      throw new AppError(409, 'A user with this email already exists');
    case 'auth/phone-number-already-exists':
      throw new AppError(409, 'That phone number is already in use');
    case 'auth/invalid-password':
      throw new AppError(400, 'Password must be at least 6 characters');
    case 'auth/invalid-email':
      throw new AppError(400, 'That email address is invalid');
    default:
      throw err;
  }
}

export const userService = {
  async list(params?: { search?: string; role?: UserRole; isActive?: boolean }) {
    let q: FirebaseFirestore.Query = users();
    if (params?.role) q = q.where('role', '==', params.role);
    if (params?.isActive !== undefined) q = q.where('isActive', '==', params.isActive);

    if (params?.search) {
      const lower = params.search.toLowerCase();
      const end = lower + '';
      const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
      const [byName, byEmail] = await Promise.all([
        users()
          .where('nameLower', '>=', lower)
          .where('nameLower', '<=', end)
          .limit(50)
          .get(),
        users()
          .where('emailLower', '>=', lower)
          .where('emailLower', '<=', end)
          .limit(50)
          .get(),
      ]);
      [...byName.docs, ...byEmail.docs].forEach((d) => merged.set(d.id, d));
      let rows = Array.from(merged.values()).map((d) => ({
        id: d.id,
        data: d.data() as UserDoc,
      }));
      if (params.role) rows = rows.filter((r) => r.data.role === params.role);
      if (params.isActive !== undefined)
        rows = rows.filter((r) => r.data.isActive === params.isActive);
      rows.sort((a, b) => b.data.createdAt.toMillis() - a.data.createdAt.toMillis());
      return rows.map((r) => shape(r.id, r.data));
    }

    const snap = await q.orderBy('createdAt', 'desc').get();
    return snap.docs.map((d) => shape(d.id, d.data() as UserDoc));
  },

  async getById(id: string) {
    const doc = await users().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    return shape(doc.id, doc.data() as UserDoc);
  },

  async create(input: CreateUserInput) {
    const email = input.email.toLowerCase();
    if (await findByEmail(email)) {
      throw new AppError(409, 'User with this email already exists');
    }

    const role = input.role || UserRole.CASHIER;
    const tenantId = getTenantId();
    const tenantSlug = getTenantSlug();

    // Create the Firebase Auth user. The phone is deliberately NOT sent to
    // Auth: staff sign in with email + password, so the phone is contact info
    // only (stored on the Firestore doc below). Firebase Auth would reject any
    // non-E.164 phone (e.g. a local "054…" number) and enforce global
    // uniqueness — neither of which we want for a contact field.
    const authUser = await adminAuth()
      .createUser({
        email,
        password: input.password,
        displayName: input.name,
        disabled: false,
      })
      .catch(mapAuthError);

    try {
      // Set tenant + role custom claims so the client's ID token carries them.
      await setUserClaims(authUser.uid, { tenantId, tenantSlug, role });

      // Mirror to Firestore (uid as doc id).
      const ref = users().doc(authUser.uid);
      const now = FieldValue.serverTimestamp();
      await ref.set({
        email,
        emailLower: email,
        name: input.name,
        nameLower: input.name.toLowerCase(),
        phone: input.phone ?? null,
        role,
        isActive: true,
        // Branch membership: default to the "Main" branch; admins span all
        // branches. Admins can reassign these once multi-branch is enabled.
        branchIds: input.branchIds && input.branchIds.length ? input.branchIds : [DEFAULT_BRANCH_ID],
        allBranches:
          typeof input.allBranches === 'boolean'
            ? input.allBranches
            : role === UserRole.ADMIN ||
              role === UserRole.OWNER ||
              role === UserRole.SYSTEM_ADMIN,
        // New staff sign in with the admin-set temporary password, then are
        // forced to set their own on first login (router guards /change-password).
        mustChangePassword: true,
        // Baseline for the password-expiry policy; restamped on every reset.
        passwordChangedAt: now,
        createdAt: now,
        updatedAt: now,
        lastLoginAt: null,
      });
      const after = await ref.get();
      return shape(authUser.uid, after.data() as UserDoc);
    } catch (err) {
      // A step after Auth-user creation failed (claims or Firestore write).
      // Remove the orphaned Auth user so its email isn't permanently blocked
      // from being re-created.
      await adminAuth()
        .deleteUser(authUser.uid)
        .catch(() => undefined);
      throw err;
    }
  },

  async update(id: string, input: UpdateUserInput) {
    const ref = users().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    const cur = doc.data() as UserDoc;

    if (input.email && input.email.toLowerCase() !== cur.email) {
      if (await findByEmail(input.email)) {
        throw new AppError(409, 'Email is already in use');
      }
    }

    const authUpdate: Record<string, unknown> = {};
    if (input.email) authUpdate.email = input.email.toLowerCase();
    if (input.name) authUpdate.displayName = input.name;
    // Phone is contact-info only and is persisted to Firestore below; it is
    // never sent to Firebase Auth (which requires E.164 + global uniqueness).
    if (input.isActive !== undefined) authUpdate.disabled = !input.isActive;
    if (Object.keys(authUpdate).length > 0) {
      await adminAuth().updateUser(id, authUpdate).catch(mapAuthError);
    }

    if (input.role !== undefined && input.role !== cur.role) {
      await setUserClaims(id, {
        tenantId: getTenantId(),
        tenantSlug: getTenantSlug(),
        role: input.role,
      });
      // Force a re-auth so the new role takes effect immediately.
      await revokeUser(id);
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.email) {
      patch.email = input.email.toLowerCase();
      patch.emailLower = input.email.toLowerCase();
    }
    if (input.name) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.phone !== undefined) patch.phone = input.phone ?? null;
    if (input.role !== undefined) patch.role = input.role;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.branchIds !== undefined) patch.branchIds = input.branchIds;
    if (input.allBranches !== undefined) patch.allBranches = input.allBranches;
    await ref.update(patch);

    const after = await ref.get();
    return shape(ref.id, after.data() as UserDoc);
  },

  async deactivate(id: string) {
    const ref = users().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    await adminAuth().updateUser(id, { disabled: true });
    await revokeUser(id);
    await ref.update({
      isActive: false,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { message: 'User deactivated successfully' };
  },

  async resetPassword(id: string, newPassword: string) {
    const ref = users().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'User not found');
    await adminAuth().updateUser(id, { password: newPassword });
    await ref.update({
      mustChangePassword: true,
      passwordChangedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { message: 'Password reset successfully' };
  },
};
