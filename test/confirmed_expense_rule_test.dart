import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('explicit Expense applies scoped rule atomically and retries stale save', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final categoryId = catalog.categories.first.uuid;
    final globalCategoryId = catalog.categories[1].uuid;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    final committed = <String>[];
    List<String>? pending;
    var failAutomatic = true;
    var includeRules = true;
    var ruleReads = 0;
    var nextTransaction = 0;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) {
            pending = [];
            return {'transactionId': ++nextTransaction};
          }
          if (sql.startsWith('ROLLBACK')) pending = null;
          if (sql.startsWith('COMMIT')) { committed.addAll(pending!); pending = null; }
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) {
            expect(args['transactionId'], isNotNull);
            ruleReads++;
            if (!includeRules) return <Map<String, Object?>>[];
            return [
              {'normalized_key': 'sample shop', 'account_id': null, 'category_id': globalCategoryId, 'origin': 'userWritten'},
              {'normalized_key': 'sample shop', 'account_id': 'account-1', 'category_id': categoryId, 'origin': 'userVerified'},
            ];
          }
          if (sql.contains('FROM ledger_accounts')) return [
            {'id': 'account-1', 'type': 'bankSavings', 'currency': 'INR', 'institution': null, 'alias': 'Everyday', 'suffix': null},
          ];
          if (sql.contains('FROM ledger_categories')) return [
            {'id': categoryId, 'name': 'Sample category', 'primary_label': 'Other', 'is_builtin': 1},
            {'id': globalCategoryId, 'name': 'Global category', 'primary_label': 'Other', 'is_builtin': 1},
          ];
          return <Map<String, Object?>>[];
        case 'update':
          expect(args['transactionId'], isNotNull);
          if (sql.contains('SET automatic_category_id')) {
            if (failAutomatic) return 0;
            expect(args['arguments'], contains(categoryId));
            expect(args['arguments'], isNot(contains(globalCategoryId)));
          } else {
            expect(sql, contains('selected_category_id = NULL'));
            expect(args['arguments'], contains(1));
          }
          pending!.add(sql);
          return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    LedgerEntry entryFor(LedgerEntrySource source) => LedgerEntry(id: 'entry', userSelectedAccountId: 'account-1',
      hasCategoryOverride: true, needsReview: true,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1250, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        merchantLabel: 'Sample shop',
        provenance: LedgerEntryProvenance(source: source),
      ));
    var entry = entryFor(LedgerEntrySource.statement);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(ruleReads, 0);
    await tester.ensureVisible(find.byKey(const Key('ledger-treatment')));
    await tester.tap(find.byKey(const Key('ledger-treatment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Expense').last);
    await tester.pumpAndSettle();
    final save = find.text('Save and mark reviewed');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('This transaction changed. Close and reopen its details.'), findsOneWidget);
    expect(committed, isEmpty);
    failAutomatic = false;
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(committed, hasLength(2));
    expect(committed.first, contains('selected_treatment'));
    expect(committed.last, contains('automatic_category_id'));
    expect(ruleReads, 2);

    entry = entryFor(LedgerEntrySource.notification);
    includeRules = false;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('ledger-treatment')));
    await tester.tap(find.byKey(const Key('ledger-treatment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Expense').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(ruleReads, 3);
    expect(committed, hasLength(3));
    expect(committed.last, contains('selected_treatment'));
  });
}
