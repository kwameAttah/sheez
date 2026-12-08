// Firebase configuration for the `sheez-app` project.
//
// The web values come from the Firebase console's web app config. Native (Android/iOS/
// desktop) app IDs are filled in by running `flutterfire configure
// --project=sheez-app`, which regenerates this file. Until then, native builds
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

  // From the Firebase console (sheez-app web app).
  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyB9y4iYv7XQD92L3Wd3vdFM4xWg2lwNJDs',
    authDomain: 'sheez-app.firebaseapp.com',
    projectId: 'sheez-app',
    storageBucket: 'sheez-app.firebasestorage.app',
    messagingSenderId: '143770629649',
    appId: '1:143770629649:web:905b2c6e0b985ae53ea3b0',
    measurementId: 'G-Z26H2BK9GW',
  );

  // Placeholder — replace by running `flutterfire configure`.
  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyB9y4iYv7XQD92L3Wd3vdFM4xWg2lwNJDs',
    appId: '1:143770629649:android:0000000000000000000000',
    messagingSenderId: '143770629649',
    projectId: 'sheez-app',
    storageBucket: 'sheez-app.firebasestorage.app',
  );

  // Placeholder — replace by running `flutterfire configure`.
  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyB9y4iYv7XQD92L3Wd3vdFM4xWg2lwNJDs',
    appId: '1:143770629649:ios:0000000000000000000000',
    messagingSenderId: '143770629649',
    projectId: 'sheez-app',
    storageBucket: 'sheez-app.firebasestorage.app',
    iosBundleId: 'com.gofoodbase.foodbaseMobile',
  );
}
