// Firebase configuration for the `gofoodbase` project.
//
// The web values mirror `../client/src/lib/firebase.ts`. Native (Android/iOS/
// desktop) app IDs are filled in by running `flutterfire configure
// --project=gofoodbase`, which regenerates this file. Until then, native builds
// fall back to the web config's shared keys, which is enough for Auth +
// Firestore + Storage against the same project on most platforms.
//
// ignore_for_file: lines_longer_than_80_chars

import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      case TargetPlatform.macOS:
        return ios;
      case TargetPlatform.windows:
      case TargetPlatform.linux:
        return web;
      default:
        return web;
    }
  }

  // From client/src/lib/firebase.ts
  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyAgniXDoN_XXj2y21aXv8Ia7oP1ZVSw4ko',
    authDomain: 'gofoodbase.firebaseapp.com',
    projectId: 'gofoodbase',
    storageBucket: 'gofoodbase.firebasestorage.app',
    messagingSenderId: '813476037216',
    appId: '1:813476037216:web:bbd2e5313f64a2ff97f905',
    measurementId: 'G-N7JWDJHNZS',
  );

  // Placeholder — replace by running `flutterfire configure`.
  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyAgniXDoN_XXj2y21aXv8Ia7oP1ZVSw4ko',
    appId: '1:813476037216:android:0000000000000000000000',
    messagingSenderId: '813476037216',
    projectId: 'gofoodbase',
    storageBucket: 'gofoodbase.firebasestorage.app',
  );

  // Placeholder — replace by running `flutterfire configure`.
  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyAgniXDoN_XXj2y21aXv8Ia7oP1ZVSw4ko',
    appId: '1:813476037216:ios:0000000000000000000000',
    messagingSenderId: '813476037216',
    projectId: 'gofoodbase',
    storageBucket: 'gofoodbase.firebasestorage.app',
    iosBundleId: 'com.gofoodbase.foodbaseMobile',
  );
}
