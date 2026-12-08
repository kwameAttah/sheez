/**
 * Firebase Admin SDK — default app for the sheez project.
 * This is the new app database (replacing per-tenant Postgres schemas).
 *
 * Lives alongside firebase-admin.ts which initializes a *named* app for the
 * cross-project asetena-ride/rides settlement Firestore.
 *
 * Credentials:
 *   - On Cloud Run / Cloud Functions: Application Default Credentials.
 *   - Locally: GOOGLE_APPLICATION_CREDENTIALS pointing at a sheez service-account JSON.
 *     See FIREBASE_SETUP.md step 6.
 */
import { initializeApp, getApps, applicationDefault, App } from 'firebase-admin/app';
import { getFirestore, Firestore } from 'firebase-admin/firestore';

const PROJECT_ID = 'sheez-app';

function getDefaultApp(): App {
  // The default (unnamed) app may already be initialized by another module.
  const existing = getApps().find((a) => a.name === '[DEFAULT]');
  if (existing) return existing;
  return initializeApp({
    credential: applicationDefault(),
    projectId: PROJECT_ID,
  });
}

// The sheez Firestore was provisioned as a named database (`default`)
// rather than the unnamed `(default)` Firebase typically creates. The SDK
// requires an explicit database id when the database isn't `(default)`.
const FIRESTORE_DB_ID = process.env.FIRESTORE_DB_ID || 'default';

let _db: Firestore | null = null;
export function appDb(): Firestore {
  if (_db) return _db;
  _db = getFirestore(getDefaultApp(), FIRESTORE_DB_ID);
  return _db;
}
