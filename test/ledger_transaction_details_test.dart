import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('detail selections update ledger without changing observed evidence', (tester) async {
    // Large asset strings are decoded in an isolate outside widget fake time.
    await tester.runAsync(
      () => rootBundle.loadString(BuiltInCategoryCatalog.assetPath),
    );
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final updates = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'execute': return null;
        case 'update': updates.add(sql); return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    final entry = LedgerEntry(
      id: 'entry', needsReview: true,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1250, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Transaction details'), findsOneWidget);
    expect(find.textContaining('Observed amount:'), findsOneWidget);
    expect(find.textContaining('Source date:'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('ledger-treatment')));
    await tester.tap(find.byKey(const Key('ledger-treatment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Expense').last);
    await tester.pumpAndSettle();
    final save = find.text('Save and mark reviewed');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(updates, hasLength(1));
    expect(updates.single, contains('selected_treatment'));
    expect(updates.single, isNot(matches(r'(?:SET |, )"?minor_units"?\s*=')));
    expect(updates.single, isNot(matches(r'(?:SET |, )"?source_date"?\s*=')));
  });
}
