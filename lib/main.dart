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
  runApp(const ProviderScope(child: FoodbaseApp()));
}
