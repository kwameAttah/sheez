import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'firebase_options.dart';
import 'src/app.dart';
import 'src/core/web/url_strategy.dart';
import 'src/features/offline/data/offline_db.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Clean path URLs on web (so the landing is served at `/`); no-op elsewhere.
  configureUrlStrategy();
  await Future.wait([
    Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform),
    OfflineDb.init(), // Hive — local cache + offline outbox
  ]);
  await _useEmulatorsIfAsked();
  runApp(const ProviderScope(child: FoodbaseApp()));
}

/// LOCAL QA ONLY: `--dart-define=USE_FIREBASE_EMULATORS=true` points Auth and
/// Firestore at the local emulators (ports from firebase.json) so the whole app
/// can be driven end-to-end against `firebase emulators:start` and a local
/// server. A compile-time constant, false by default: a normal build never
/// contains a path that talks to an emulator.
const _useEmulators = bool.fromEnvironment('USE_FIREBASE_EMULATORS');
const _emulatorHost = String.fromEnvironment('FIREBASE_EMULATOR_HOST', defaultValue: 'localhost');

Future<void> _useEmulatorsIfAsked() async {
  if (!_useEmulators) return;
  await FirebaseAuth.instance.useAuthEmulator(_emulatorHost, 9099);
  FirebaseFirestore.instance.useFirestoreEmulator(_emulatorHost, 8181);
}
