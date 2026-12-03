import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('empty search creates and selects a private category; cancel preserves selection', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final original = catalog.categories.first;
    final rows = <Map<String, Object?>>[
      for (final category in catalog.categories)
        {'id': category.uuid, 'name': category.primaryName, 'primary_label': category.primaryLabel,
          'reporting_label_override': null, 'is_builtin': 1},
      {'id': 'existing', 'name': 'Sample private category', 'primary_label': 'Personal',
        'reporting_label_override': null, 'is_builtin': 0},
    ];
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final updates = <List<Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = (args?['arguments'] as List<Object?>?) ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_categories')) return rows;
          return <Map<String, Object?>>[];
        case 'execute': return null;
        case 'insert':
          expect(sql, contains('INTO ledger_categories'));
          final names = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!.split(',').map((s) => s.trim().replaceAll('"', '')).toList();
          rows.add(Map<String, Object?>.fromIterables(names, values));
          return 1;
        case 'update': updates.add(values); return 1;
        default: throw StateError('Unexpected database operation');
      }
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previousFactory; });
    final entry = LedgerEntry(id: 'entry', userSelectedCategoryId: original.uuid,
      userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(amount: MinorUnitMoney(minorUnits: -10000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement)));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final amount = find.byKey(const Key('ledger-confirmed-amount'));
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '200');
    Future<void> openPicker() async {
      await tester.ensureVisible(find.byKey(const Key('ledger-category')));
      await tester.tap(find.byKey(const Key('ledger-category')));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Search categories'), 'No matching sample category');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add private category'));
      await tester.pumpAndSettle();
    }
    await openPicker();
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(find.text('Enter a value.'), findsNWidgets(2));
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(find.text('Category: ${original.primaryName}'), findsOneWidget);
    expect(rows.where((row) => row['is_builtin'] == 0), hasLength(1));
    await openPicker();
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Sample private category');
    await tester.enterText(find.widgetWithText(TextField, 'Reporting label'), 'Personal');
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    final privateRows = rows.where((row) => row['is_builtin'] == 0).toList();
    expect(privateRows, hasLength(2));
    final created = privateRows.last;
    expect(find.text('Category: Sample private category'), findsOneWidget);
    await tester.ensureVisible(amount);
    expect(tester.widget<EditableText>(
      find.descendant(of: amount, matching: find.byType(EditableText)),
    ).controller.text, '200');
    await tester.ensureVisible(find.text('Save changes'));
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(updates.single, contains(created['id']));
    expect(updates.single, contains(-20000));
  });
}
