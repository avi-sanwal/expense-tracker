import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('picker cancels, saves private category, and clears it', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final builtIn = catalog.categories.first;
    const privateId = '9e6e1521-bb7b-4df1-9c07-63a95ed87b01';
    const privateName = 'Sample private category';
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final updates = <({String sql, List<Object?> values})>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = (args?['arguments'] as List<Object?>?) ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_categories')) {
            return [
              for (final category in catalog.categories)
                {'id': category.uuid, 'name': category.primaryName,
                  'primary_label': category.primaryLabel,
                  'reporting_label_override': null, 'is_builtin': 1},
              {'id': privateId, 'name': privateName, 'primary_label': 'Private',
                'reporting_label_override': null, 'is_builtin': 0},
            ];
          }
          return <Map<String, Object?>>[];
        case 'execute': return null;
        case 'update': updates.add((sql: sql, values: values)); return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });

    var selectedId = builtIn.uuid;
    LedgerEntry entry() => LedgerEntry(
      id: 'entry',
      userSelectedCategoryId: selectedId,
      userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1250, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
        merchantLabel: 'Sample merchant',
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry()),
        child: const Text('Open'))))));

    Future<void> openDetails() async {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }
    Future<void> openPicker() async {
      final category = find.byKey(const Key('ledger-category'));
      await tester.ensureVisible(category);
      await tester.tap(category);
      await tester.pumpAndSettle();
      expect(find.text('Choose category'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Search categories'), findsOneWidget);
    }
    Future<void> save() async {
      final button = find.text('Save changes');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    Object? categoryValue(({String sql, List<Object?> values}) update) {
      final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
          .firstMatch(update.sql)!.group(1)!.split(',');
      var valueIndex = 0;
      for (final assignment in assignments) {
        final parts = assignment.split('=');
        final expression = parts[1].trim();
        if (parts[0].trim() == 'selected_category_id') {
          if (expression.toUpperCase() == 'NULL') return null;
          expect(expression, '?');
          return update.values[valueIndex];
        }
        if (expression == '?') valueIndex++;
      }
      throw StateError('Category assignment is missing');
    }

    await openDetails();
    expect(find.text('Category: ${builtIn.primaryName}'), findsOneWidget);
    await openPicker();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Category: ${builtIn.primaryName}'), findsOneWidget);
    expect(updates, isEmpty);

    await openPicker();
    await tester.enterText(find.widgetWithText(TextField, 'Search categories'), privateName);
    await tester.pumpAndSettle();
    await tester.tap(find.ancestor(
      of: find.text(privateName), matching: find.byType(ListTile),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Category: $privateName'), findsOneWidget);
    await save();
    expect(updates, hasLength(1));
    expect(categoryValue(updates.last), privateId);
    expect(updates.last.sql, isNot(matches(r'(?:SET |, )"?minor_units"?\s*=')));
    expect(updates.last.sql, isNot(matches(r'(?:SET |, )"?source_date"?\s*=')));
    expect(updates.last.sql, isNot(matches(r'(?:SET |, )"?merchant_label"?\s*=')));

    selectedId = privateId;
    await openDetails();
    await openPicker();
    await tester.tap(find.text('Uncategorized').last);
    await tester.pumpAndSettle();
    expect(find.text('Category: Uncategorized'), findsOneWidget);
    await save();
    expect(updates, hasLength(2));
    expect(categoryValue(updates.last), isNull);
  });
}
