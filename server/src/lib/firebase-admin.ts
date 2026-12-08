/**
 * Firebase Admin SDK — connects to the asetena-ride project, named
 * database "rides". This is where sheez-firebase stores restaurant
 * settlement + earnings + payouts documents, so foodBase/server reads/writes
 * the SAME records the Asetena checkout flow and Cloud Functions see.
 *
 * Configured via env:
 *   RIDE_SERVICE_ACCOUNT_PATH — absolute path to the service account JSON
 *     (e.g. /Users/you/path/asetena-ride-firebase-adminsdk-*.json)
 *   OR
 *   RIDE_SERVICE_ACCOUNT_JSON — the entire JSON as a single env var
 *
 * If neither is set, Application Default Credentials are used (works on GCP
 * but NOT locally unless `gcloud auth application-default login` was run).
 */
import { readFileSync } from 'fs';
import { initializeApp, getApps, cert, applicationDefault, App } from 'firebase-admin/app';
import { getFirestore, Firestore } from 'firebase-admin/firestore';

const APP_NAME = 'asetena-ride';
const PROJECT_ID = 'asetena-ride';
const DB_NAME = 'rides';

function loadCredential() {
  const inline = process.env.RIDE_SERVICE_ACCOUNT_JSON;
  if (inline && inline.trim().length > 0) {
    try {
      return cert(JSON.parse(inline));
    } catch (e) {
      console.error('[firebase-admin] Failed to parse RIDE_SERVICE_ACCOUNT_JSON', e);
    }
  }
  const path = process.env.RIDE_SERVICE_ACCOUNT_PATH;
  if (path && path.trim().length > 0) {
    try {
      return cert(JSON.parse(readFileSync(path, 'utf8')));
    } catch (e) {
      console.error(`[firebase-admin] Failed to load service account at ${path}`, e);
    }
  }
  return applicationDefault();
}

function getRiderApp(): App {
  const existing = getApps().find((a) => a.name === APP_NAME);
  if (existing) return existing;
  return initializeApp(
    { credential: loadCredential(), projectId: PROJECT_ID },
    APP_NAME
  );
}

let _db: Firestore | null = null;
export function riderDb(): Firestore {
  if (_db) return _db;
  _db = getFirestore(getRiderApp(), DB_NAME);
  return _db;
}
