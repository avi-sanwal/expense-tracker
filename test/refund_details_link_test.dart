import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('reviewed refund links to selected expense and unlinks on reopening', (tester) async {
    installLedgerCategoryAsset();
    final fixture = _RefundDetailsDatabase();
    fixture.install();
    final refund = LedgerEntry(
      id: 'refund', userSelectedTreatment: LedgerEntryTreatment.refund,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: 300, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );
    TransactionDetailsResult? result;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () async { result = await showTransactionDetailsSheet(context, refund); },
        child: const Text('Open details'))))));
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tap(find.text('Open details'));
    await tap(find.text('Link refund'));
    expect(find.text('Choose refund target'), findsOneWidget);
    await tap(find.text('Sample purchase'));
    await tap(find.text('Link refund').last);
    expect(result?.message, 'Refund linked.');
    expect(fixture.links, [{'refund_entry_id': 'refund', 'expense_entry_id': 'purchase', 'component_kind': null}]);
    await tap(find.text('Open details'));
    expect(find.text('Linked refund target'), findsOneWidget);
    await tap(find.text('Unlink refund'));
    expect(result?.message, 'Refund unlinked.');
    expect(fixture.links, isEmpty);
  });

  testWidgets('refund picker explains when no target can cover the credit', (tester) async {
    installLedgerCategoryAsset();
    final fixture = _RefundDetailsDatabase();
    fixture.entries.removeWhere((entry) => entry['id'] == 'purchase');
    fixture.install();
    final refund = LedgerEntry(
      id: 'refund', userSelectedTreatment: LedgerEntryTreatment.refund,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: 300, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, refund),
        child: const Text('Open details'))))));
    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Link refund'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Link refund'));
    await tester.pumpAndSettle();
    expect(find.text('No eligible expense or payment charge can cover this refund.'), findsOneWidget);
    expect(fixture.links, isEmpty);
  });

  testWidgets('same-merchant targets show account and category and link the chosen entry', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
    installLedgerCategoryAsset();
    final fixture = _RefundDetailsDatabase();
    fixture.entries.singleWhere((row) => row['id'] == 'purchase').addAll({
      'selected_account_id': 'account-a', 'selected_category_id': 'category-a', 'category_override': 1,
    });
    fixture.entries.add({
      ...fixture.entries.singleWhere((row) => row['id'] == 'purchase'),
      'id': 'purchase-two', 'selected_account_id': 'account-b', 'selected_category_id': 'category-b',
    });
    fixture.accounts.addAll([
      {'id': 'account-a', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Daily', 'suffix': '0042'},
      {'id': 'account-b', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Bills', 'suffix': '0123'},
    ]);
    fixture.categories.addAll([
      {'id': 'category-a', 'name': 'Food', 'primary_label': 'Family', 'is_builtin': 0},
      {'id': 'category-b', 'name': 'Travel', 'primary_label': 'Family', 'is_builtin': 0},
    ]);
    fixture.install();
    final refund = LedgerEntry(id: 'refund', userSelectedTreatment: LedgerEntryTreatment.refund,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: 300, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, refund), child: const Text('Open details'))))));
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tap(find.text('Open details'));
    await tap(find.text('Link refund'));
    expect(find.textContaining('Account: Daily · ending 0042'), findsOneWidget);
    expect(find.textContaining('Category: Food'), findsOneWidget);
    expect(find.textContaining('Account: Bills · ending 0123'), findsOneWidget);
    expect(find.textContaining('Category: Travel'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Daily.*0042.*Food', dotAll: true)), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Bills.*0123.*Travel', dotAll: true)), findsOneWidget);
    await tap(find.textContaining('Account: Bills · ending 0123'));
    await tap(find.text('Link refund').last);
    expect(fixture.links.single['expense_entry_id'], 'purchase-two');
    await tap(find.text('Open details'));
    expect(find.textContaining('Account: Bills · ending 0123'), findsOneWidget);
    expect(find.textContaining('Category: Travel'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Bills.*0123.*Travel', dotAll: true)), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });
}

class _RefundDetailsDatabase {
  final links = <Map<String, Object?>>[];
  final accounts = <Map<String, Object?>>[];
  final categories = <Map<String, Object?>>[];
  final entries = <Map<String, Object?>>[
    {'id': 'refund', 'minor_units': 300, 'currency_code': 'INR', 'currency_precision': 2,
      'source_date': '2026-01-02', 'source_date_precision': 'calendarDate', 'source': 'manual',
      'selected_treatment': 'refund', 'needs_review': 0, 'possible_duplicate': 0},
    {'id': 'purchase', 'minor_units': -1000, 'currency_code': 'INR', 'currency_precision': 2,
      'source_date': '2026-01-01', 'source_date_precision': 'calendarDate', 'source': 'manual',
      'merchant_label': 'Sample purchase', 'selected_treatment': 'expense',
      'needs_review': 0, 'possible_duplicate': 0},
  ];
  var nextTransaction = 0;

  void install() {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++nextTransaction};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return accounts;
          if (sql.contains('FROM ledger_categories')) return categories;
          if (sql.contains('FROM ledger_entries')) {
            return entries.where((entry) => values.isEmpty || values.contains(entry['id'])).toList();
          }
          if (sql.contains('FROM ledger_refund_links')) {
            return links.where((row) {
              if (values.isEmpty) return true;
              if (sql.contains(' OR ')) return row['refund_entry_id'] == values[0] || row['expense_entry_id'] == values[1];
              if (sql.contains('refund_entry_id = ?')) return row['refund_entry_id'] == values[0];
              return row['expense_entry_id'] == values[0] && row['component_kind'] == (values.length > 1 ? values[1] : null);
            }).toList();
          }
          return <Map<String, Object?>>[];
        case 'insert':
          if (sql.contains('INTO ledger_refund_links')) {
            links.add({'refund_entry_id': values[0], 'expense_entry_id': values[1],
              'component_kind': values.length > 2 ? values[2] : null});
            return 1;
          }
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_refund_links')) {
            final before = links.length;
            links.removeWhere((row) => row['refund_entry_id'] == values[0] &&
                row['expense_entry_id'] == values[1] &&
                row['component_kind'] == (values.length > 2 ? values[2] : null));
            return before - links.length;
          }
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previous;
    });
  }
}
