import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('confirms and clears a one-sided transfer without creating a second entry', (tester) async {
    installLedgerCategoryAsset();
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    String? counterparty;
    var writes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) {
            final rows = [
              {'id': 'bank', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Bank'},
              {'id': 'investment', 'type': 'investment', 'currency': 'INR', 'alias': 'Investment'},
            ];
            final values = args['arguments'] as List? ?? [];
            return sql.contains('WHERE') ? rows.where((row) => values.contains(row['id'])).toList() : rows;
          }
          if (sql.contains('FROM ledger_categories') || sql.contains('FROM ledger_duplicate_reviews') ||
              sql.contains('FROM ledger_transfers')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) {
            if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL') && counterparty == null) return <Map<String, Object?>>[];
            return [{'id': 'entry', 'source': 'manual', 'selected_account_id': 'bank',
              'selected_treatment': 'transfer', 'needs_review': 0, 'possible_duplicate': 0,
              'minor_units': -1000, 'currency_code': 'INR', 'currency_precision': 2,
              'source_date': '2026-02-01', 'source_date_precision': 'calendarDate',
              'confirmed_savings_counterparty_id': counterparty}];
          }
        case 'update':
          if (sql.startsWith('UPDATE ledger_entries') && sql.contains('confirmed_savings_counterparty_id')) {
            final values = args['arguments'] as List? ?? [];
            counterparty = sql.contains('SET confirmed_savings_counterparty_id = NULL') ? null : values.first as String;
            writes++;
            return 1;
          }
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    final entry = LedgerEntry(id: 'entry', userSelectedAccountId: 'bank',
      userSelectedTreatment: LedgerEntryTreatment.transfer,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 2, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry), child: const Text('Open'))))));
    Future<void> tapVisible(String label) async {
      final finder = find.text(label);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tapVisible('Open');
    await tapVisible('Confirm other savings account');
    expect(find.textContaining('No second transaction will be created.'), findsOneWidget);
    await tapVisible('Investment');
    expect(counterparty, 'investment');
    expect(writes, 1);
    await tapVisible('Open');
    expect(find.text('Confirmed other account: Investment'), findsOneWidget);
    await tapVisible('Clear savings confirmation');
    await tapVisible('Cancel');
    expect(counterparty, 'investment');
    await tapVisible('Clear savings confirmation');
    await tapVisible('Clear confirmation');
    expect(counterparty, isNull);
    expect(writes, 2);
  });
}
