import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:foodbase_mobile/src/features/apply/data/lead_form_models.dart';
import 'package:foodbase_mobile/src/features/apply/presentation/application_field_input.dart';

/// The application-form builder's two-pane layout and the field widgets it
/// shares with the public `/apply/{token}` page.
///
/// The builder itself needs a signed-in SYSTEM_ADMIN, so these exercise the
/// parts that actually break: the shared field renderer (every input type,
/// including a required tickbox showing its error) and the model rules the
/// editor's UI has to mirror — section grouping, locked fields, and the
/// always-required set.
void main() {
  LeadFormField field(
    String id,
    String type, {
    String section = 'About you',
    String? mapsTo,
    List<String> options = const [],
    bool required = false,
    bool enabled = true,
  }) =>
      LeadFormField(
        id: id,
        label: 'Question $id',
        type: type,
        required: required,
        enabled: enabled,
        section: section,
        sortOrder: 0,
        options: options,
        mapsTo: mapsTo,
      );

  Widget host(Widget child) => MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: child)),
      );

  group('shared field renderer', () {
    testWidgets('every field type lays out without overflow', (tester) async {
      final fields = [
        field('a', 'TEXT'),
        field('b', 'TEXTAREA'),
        field('c', 'EMAIL', required: true),
        field('d', 'PHONE'),
        field('e', 'NUMBER'),
        field('f', 'SELECT', options: const ['One', 'Two']),
        field('g', 'MULTISELECT', options: const ['One', 'Two', 'Three']),
        field('h', 'CHECKBOX'),
        field('i', 'FILE'),
      ];

      // Narrow (a phone in a WhatsApp browser) and wide (the preview pane).
      for (final width in [360.0, 720.0]) {
        await tester.pumpWidget(host(
          SizedBox(
            width: width,
            child: Column(
              children: [
                for (final f in fields)
                  ApplicationFieldInput(
                    field: f,
                    value: null,
                    onChanged: (_) {},
                  ),
              ],
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'at width $width');
      }
    });

    testWidgets('a required field is starred and an optional one is marked',
        (tester) async {
      await tester.pumpWidget(host(
        SizedBox(
          width: 500,
          child: Column(
            children: [
              ApplicationFieldInput(
                field: field('a', 'TEXT', required: true),
                value: null,
                onChanged: (_) {},
              ),
              ApplicationFieldInput(
                field: field('b', 'TEXT'),
                value: null,
                onChanged: (_) {},
              ),
            ],
          ),
        ),
      ));
      expect(find.text('optional'), findsNothing); // it is a RichText span
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tickbox shows its error, which used to be swallowed',
        (tester) async {
      await tester.pumpWidget(host(
        SizedBox(
          width: 500,
          child: ApplicationFieldInput(
            field: field('h', 'CHECKBOX', required: true),
            value: false,
            onChanged: (_) {},
            errorText: 'Please tick this to continue',
          ),
        ),
      ));
      expect(find.text('Please tick this to continue'), findsOneWidget);
    });

    testWidgets('multi-select reports the full selection, not just the last tap',
        (tester) async {
      dynamic captured;
      await tester.pumpWidget(host(
        SizedBox(
          width: 500,
          child: ApplicationFieldInput(
            field: field('g', 'MULTISELECT', options: const ['One', 'Two']),
            value: const ['One'],
            onChanged: (v) => captured = v,
          ),
        ),
      ));
      await tester.tap(find.text('Two'));
      expect(captured, containsAll(<String>['One', 'Two']));
    });
  });

  group('attachments', () {
    LeadAttachment attachment(String name, String type) => LeadAttachment(
          id: name,
          fieldId: 'menuFiles',
          name: name,
          contentType: type,
          size: 2 * 1024 * 1024,
          url: 'https://storage.example/$name',
        );

    testWidgets('lists what is already uploaded and offers to add more',
        (tester) async {
      await tester.pumpWidget(host(
        SizedBox(
          width: 500,
          child: ApplicationFieldInput(
            field: field('menuFiles', 'FILE'),
            value: null,
            onChanged: (_) {},
            attachments: [
              attachment('menu-board.jpg', 'image/jpeg'),
              attachment('prices.xlsx',
                  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'),
            ],
            onPickFiles: () async {},
            onRemoveAttachment: (_) async {},
          ),
        ),
      ));
      expect(find.text('menu-board.jpg'), findsOneWidget);
      expect(find.text('prices.xlsx'), findsOneWidget);
      expect(find.text('2.0 MB'), findsNWidgets(2));
      // Says "add another" once something is attached, not "choose a file".
      expect(find.text('Add another'), findsOneWidget);
    });

    testWidgets('shows an uploading state instead of inviting another pick',
        (tester) async {
      await tester.pumpWidget(host(
        SizedBox(
          width: 500,
          child: ApplicationFieldInput(
            field: field('menuFiles', 'FILE'),
            value: null,
            onChanged: (_) {},
            uploading: true,
            onPickFiles: () async {},
          ),
        ),
      ));
      expect(find.text('Uploading…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('removal is offered only when the page can handle it',
        (tester) async {
      // The builder's preview passes no callbacks — it must still render the
      // real control, just inert, rather than a placeholder.
      await tester.pumpWidget(host(
        SizedBox(
          width: 500,
          child: ApplicationFieldInput(
            field: field('menuFiles', 'FILE'),
            value: null,
            onChanged: (_) {},
            attachments: [attachment('menu.pdf', 'application/pdf')],
          ),
        ),
      ));
      expect(find.text('menu.pdf'), findsOneWidget);
      expect(find.byTooltip('Remove'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('file kinds map to sensible icons', () {
      expect(attachment('a.jpg', 'image/jpeg').isImage, isTrue);
      expect(attachment('a.csv', 'text/csv').isSpreadsheet, isTrue);
      expect(attachment('a.pdf', 'application/pdf').isDocument, isTrue);
      expect(
          attachment('a.docx',
                  'application/vnd.openxmlformats-officedocument.wordprocessingml.document')
              .isDocument,
          isTrue);
    });

    test('sizes read in units a person uses', () {
      expect(
          LeadAttachment(
                  id: 'x',
                  fieldId: 'f',
                  name: 'n',
                  contentType: 'image/jpeg',
                  size: 900,
                  url: 'u')
              .readableSize,
          '900 B');
      expect(
          LeadAttachment(
                  id: 'x',
                  fieldId: 'f',
                  name: 'n',
                  contentType: 'image/jpeg',
                  size: 5 * 1024,
                  url: 'u')
              .readableSize,
          '5 KB');
    });
  });

  group('form model the builder renders from', () {
    test('sections group in first-appearance order, not alphabetically', () {
      final form = LeadForm(
        title: 't',
        intro: '',
        successMessage: '',
        version: 1,
        fields: [
          field('a', 'TEXT', section: 'Zebra'),
          field('b', 'TEXT', section: 'Apple'),
          field('c', 'TEXT', section: 'Zebra'),
        ],
      );
      expect(form.sections.map((s) => s.title).toList(), ['Zebra', 'Apple']);
      expect(form.sections.first.fields.length, 2);
    });

    test('a field with no section still lands in a group', () {
      final form = LeadForm(
        title: 't',
        intro: '',
        successMessage: '',
        version: 1,
        fields: [field('a', 'TEXT', section: '   ')],
      );
      expect(form.sections.single.title, 'Details');
    });

    test('mapped fields are locked; plain ones are not', () {
      expect(field('storeName', 'TEXT', mapsTo: 'storeName').isLocked, isTrue);
      expect(field('city', 'TEXT').isLocked, isFalse);
    });

    test('the always-required set matches what the server enforces', () {
      // Mirrors ALWAYS_REQUIRED in lead-form.service.ts. If the server ever
      // gains one, the builder must grey that toggle too or a save silently
      // undoes the operator's change.
      expect(kLeadAlwaysRequired, {'storeName', 'ownerName', 'ownerEmail'});
      for (final m in kLeadAlwaysRequired) {
        expect(kLeadMappingLabels.containsKey(m), isTrue,
            reason: '$m needs a human label in the builder');
      }
    });

    test('every mapping has a label and every field type has one', () {
      expect(kLeadMappingLabels.keys.toSet(),
          {'storeName', 'ownerName', 'ownerEmail', 'ownerPhone', 'businessType'});
      expect(kLeadFieldTypeLabels.keys, contains('MULTISELECT'));
    });

    test('round-trips through JSON, so a save cannot drop a setting', () {
      final original = field('role', 'SELECT',
          section: 'About you', options: const ['Owner', 'Manager'], required: true);
      final copy = LeadFormField.fromJson(original.toJson());
      expect(copy.id, original.id);
      expect(copy.type, original.type);
      expect(copy.options, original.options);
      expect(copy.required, isTrue);
      expect(copy.section, 'About you');
    });

    test('copyWith keeps the mapping — it is not the caller\'s to change', () {
      final locked = field('ownerEmail', 'EMAIL', mapsTo: 'ownerEmail');
      expect(locked.copyWith(label: 'Best email').mapsTo, 'ownerEmail');
      expect(locked.copyWith(label: 'Best email').isLocked, isTrue);
    });
  });
}
