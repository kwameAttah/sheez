import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network/api_client.dart';
import '../features/auth/application/auth_controller.dart';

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
    onPasswordExpired: () {
      // Password policy elapsed mid-session: re-fetch /auth/me so the session's
      // passwordExpired flips true and the router sends the user to the
      // change-password screen (instead of a hard logout).
      ref.read(authControllerProvider.notifier).refreshUser();
    },
    onSubscriptionExpired: () {
      // Store's subscription ran past its grace period: bump the signal so the
      // app shell (which has a router context) navigates to the Subscription
      // page, where paying unblocks the account.
      ref.read(subscriptionExpiredSignalProvider.notifier).state++;
    },
  );
});

/// Bumped by [apiClientProvider] whenever the server rejects a request with
/// `SUBSCRIPTION_EXPIRED`. The app shell listens and routes the user to
/// `/settings/subscription` (the one surface the server keeps unblocked).
final subscriptionExpiredSignalProvider = StateProvider<int>((_) => 0);
