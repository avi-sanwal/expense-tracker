import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('automatic category, explicit Uncategorized and stale override are distinct', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final automatic = catalog.categories.first;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    var storedOverride = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      final values = List<Object?>.from(args['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_categories')) return [
            for (final category in catalog.categories)
              {'id': category.uuid, 'name': category.primaryName, 'primary_label': category.primaryLabel,
                'reporting_label_override': null, 'is_builtin': 1},
          ];
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('UPDATE ledger_entries')) {
            final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            var count = 0;
            int? nextOverride;
            for (final assignment in assignments) {
              final parts = assignment.split('=');
              if (parts.last.trim() == '?') {
                final value = values[count++];
                if (parts.first.trim() == 'category_override') nextOverride = value as int;
              }
            }
            final whereValues = values.sublist(count);
            // id, treatment, review and duplicate precede the override guard.
            if (whereValues[4] != storedOverride) return 0;
            storedOverride = nextOverride!;
            return 1;
          }
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    LedgerEntry entry(bool overridden) => LedgerEntry(id: 'entry', automaticCategoryId: automatic.uuid,
      hasCategoryOverride: overridden, userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual)));
    var current = entry(false);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, current), child: const Text('Open'))))));
    Future<void> tapVisible(String label) async {
      final finder = find.text(label);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tapVisible('Open');
    expect(find.text('Category: ${automatic.primaryName}'), findsOneWidget);
    await tapVisible('Category: ${automatic.primaryName}');
    await tapVisible('Cancel');
    expect(find.text('Category: ${automatic.primaryName}'), findsOneWidget);
    await tapVisible('Category: ${automatic.primaryName}');
    await tapVisible('Uncategorized');
    expect(find.text('Category: Uncategorized'), findsOneWidget);
    storedOverride = 1;
    await tapVisible('Save changes');
    expect(find.text('This transaction changed. Close and reopen its details.'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    current = entry(true);
    await tapVisible('Open');
    expect(find.text('Category: Uncategorized'), findsOneWidget);
    await tapVisible('Use automatic category');
    expect(find.text('Category: ${automatic.primaryName}'), findsOneWidget);
    await tapVisible('Save changes');
    expect(storedOverride, 0);
  });
}
