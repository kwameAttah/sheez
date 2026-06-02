import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network/api_client.dart';

/// Firebase singletons.
final firebaseAuthProvider = Provider<FirebaseAuth>((ref) => FirebaseAuth.instance);
final firestoreProvider = Provider<FirebaseFirestore>((ref) => FirebaseFirestore.instance);
final firebaseStorageProvider = Provider<FirebaseStorage>((ref) => FirebaseStorage.instance);

/// Streams Firebase auth state — the single source of truth for "is signed in",
/// mirroring `onAuthStateChanged` wired in the web app's `App.tsx`.
final authStateChangesProvider = StreamProvider<User?>((ref) {
  return ref.watch(firebaseAuthProvider).authStateChanges();
});

/// The shared [ApiClient]. The 401/402 hooks are wired here so every repository
/// inherits the global sign-out / credits behaviour.
final apiClientProvider = Provider<ApiClient>((ref) {
  final auth = ref.watch(firebaseAuthProvider);
  return ApiClient(
    auth: auth,
    onUnauthorized: () async {
      // The authStateChanges stream will flip the router redirect to /login.
      await auth.signOut();
    },
    onPaymentRequired: () {
      // Phase 6 (credits) wires a buy-credits modal here.
    },
  );
});
