import 'dart:convert';

import 'package:flutter/material.dart';

import 'src/core/theme/app_theme.dart';
import 'src/features/pos/application/customer_display_snapshot.dart';
import 'src/features/pos/presentation/customer_display_view.dart';

/// Entry-point for the Flutter engine that renders on the customer-facing
/// secondary display of a dual-screen Android POS terminal.
///
/// It deliberately does NOT initialize Firebase or Riverpod: the second screen
/// is purely presentational and is fed everything it needs (branding, currency,
/// line items, total) as a JSON [CustomerDisplaySnapshot] transferred from the
/// main engine — no network or auth in this isolate.
///
/// TASK-5 SEAM: wrap [CustomerDisplayView] in the plugin's `SecondaryDisplay`
/// widget so incoming data reaches [_CustomerDisplayAppState.onData]:
///   return SecondaryDisplay(callback: (args) => state.onData(args as String));
/// (`presentation_displays` calls back with the string passed to
/// `transferDataToPresentation`.)
@pragma('vm:entry-point')
void secondaryDisplayMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CustomerDisplayApp());
}

class CustomerDisplayApp extends StatefulWidget {
  const CustomerDisplayApp({super.key});

  @override
  State<CustomerDisplayApp> createState() => _CustomerDisplayAppState();
}

class _CustomerDisplayAppState extends State<CustomerDisplayApp> {
  CustomerDisplaySnapshot _snapshot =
      CustomerDisplaySnapshot.idle(storeName: 'goFoodBase');

  /// Called by the Presentation data channel with a JSON snapshot string.
  void onData(String json) {
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      setState(() => _snapshot = CustomerDisplaySnapshot.fromJson(map));
    } catch (_) {
      // Ignore malformed frames — keep showing the last good snapshot.
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: Scaffold(body: CustomerDisplayView(snapshot: _snapshot)),
    );
  }
}
