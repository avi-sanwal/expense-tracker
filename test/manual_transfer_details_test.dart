import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('selects and confirms a reviewed opposite transfer entry', (tester) async {
    installLedgerCategoryAsset();
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    final rows = [
      {'id': 'out', 'source': 'manual', 'selected_account_id': 'bank', 'selected_treatment': 'transfer', 'needs_review': 0, 'possible_duplicate': 0, 'minor_units': -1000, 'currency_code': 'INR', 'currency_precision': 2, 'source_date': '2026-01-01', 'source_date_precision': 'calendarDate'},
      {'id': 'in', 'source': 'manual', 'merchant_label': 'Sample transfer', 'selected_account_id': 'investment', 'selected_treatment': 'transfer', 'needs_review': 0, 'possible_duplicate': 0, 'minor_units': 1000, 'currency_code': 'INR', 'currency_precision': 2, 'source_date': '2026-01-01', 'source_date_precision': 'calendarDate'},
    ];
    final accounts = [
      {'id': 'bank', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Daily savings account for everyday household purchases', 'suffix': '0042'},
      {'id': 'investment', 'type': 'investment', 'currency': 'INR', 'alias': 'Savings', 'suffix': '0123'},
    ];
    final links = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      final values = args['arguments'] as List? ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return accounts.where((row) => values.isEmpty || values.contains(row['id'])).toList();
          if (sql.contains('FROM ledger_entries')) {
            if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
            return rows.where((row) => values.isEmpty || values.contains(row['id'])).toList();
          }
          if (sql.contains('FROM ledger_transfers')) return links;
          if (sql.contains('FROM ledger_categories') || sql.contains('FROM ledger_duplicate_reviews') || sql.contains('FROM ledger_refund_links')) return <Map<String, Object?>>[];
        case 'insert':
          if (sql.contains('INTO ledger_transfers')) {
            links.add({'outgoing_entry_id': values[0], 'incoming_entry_id': values[1]});
            return 1;
          }
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    final entry = LedgerEntry(id: 'out', userSelectedAccountId: 'bank', userSelectedTreatment: LedgerEntryTreatment.transfer,
      observation: LedgerEntryObservation(amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual)));
    TransactionDetailsResult? result;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () async { result = await showTransactionDetailsSheet(context, entry); }, child: const Text('Open'))))));
    Future<void> tap(String label) async {
      final target = find.text(label).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    await tap('Open');
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpAndSettle();
    await tap('Find transfer entry');
    expect(find.text('Choose transfer entry'), findsOneWidget);
    expect(find.text('Confirm both entries are the same transfer.'), findsOneWidget);
    expect(find.textContaining('Current entry: Daily savings account for everyday household purchases · ending 0042\nJan 1, 2026 · -₹10'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Sample transfer'), 100,
      scrollable: find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Savings · ending 0123'), findsOneWidget);
    final transferRow = find.ancestor(of: find.text('Sample transfer'), matching: find.byType(ListTile));
    expect(find.descendant(of: transferRow, matching: find.textContaining('₹10')), findsOneWidget);
    expect(find.descendant(of: transferRow, matching: find.textContaining('Jan 1, 2024')), findsOneWidget);
    await tap('Sample transfer');
    rows[1]['minor_units'] = 900;
    await tap('Link transfer');
    expect(links, isEmpty);
    expect(find.text('This transfer changed. Close and reopen its details.'), findsOneWidget);
    rows[1]['minor_units'] = 1000;
    await tap('Find transfer entry');
    await tester.scrollUntilVisible(find.text('Sample transfer'), 100,
      scrollable: find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    await tap('Sample transfer');
    await tap('Link transfer');
    expect(links, [{'outgoing_entry_id': 'out', 'incoming_entry_id': 'in'}]);
    expect(result?.message, 'Transfer linked.');
    links.clear();
    rows.removeLast();
    await tap('Open');
    await tap('Find transfer entry');
    await tester.scrollUntilVisible(find.text('No eligible transfer entry found.'), 100,
      scrollable: find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    expect(find.text('No eligible transfer entry found.'), findsOneWidget);
  });
}
