// Smoke test for a pure presentational widget. The full app boots Firebase +
// Hive in main(), so we exercise a provider-free widget here instead.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:foodbase_mobile/src/core/widgets/async_value_view.dart';

void main() {
  testWidgets('EmptyState renders its title and message', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: EmptyState(title: 'No products', message: 'Add your first one'),
        ),
      ),
    );

    expect(find.text('No products'), findsOneWidget);
    expect(find.text('Add your first one'), findsOneWidget);
  });
}
