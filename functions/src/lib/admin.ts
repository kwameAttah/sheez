import { initializeApp, getApps, applicationDefault } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';

if (!getApps().length) {
  initializeApp({
    credential: applicationDefault(),
    projectId: 'sheez-app',
  });
}

// Named-database setup: the sheez Firestore is `default` (not the
// `(default)` Firebase normally creates). All code paths must specify it.
export const db = getFirestore(undefined as never, process.env.FIRESTORE_DB_ID || 'default');
