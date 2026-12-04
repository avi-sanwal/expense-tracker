import 'dart:convert';

import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('expense confirmation saves bundled category atomically and a rule wins', (tester) async {
    final builtIns = installLedgerCategoryAsset();
    final bundledId = builtIns.categories.first.uuid;
    final ruleId = builtIns.categories.last.uuid;
    final merchantCatalog = BundledMerchantCatalog.fromJsonStrings(
      categories: builtIns,
      registryJson: jsonEncode({'version': 1, 'merchants': [
        {'id': 'sample-shop', 'categoryMode': 'single', 'aliases': [
          {'name': 'Sample Shop', 'provenance': 'public fixture'}
        ]}
      ]}),
      verifiedMappingsJson: jsonEncode([{'merchantId': 'sample-shop',
        'digest': '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc',
        'scope': 'sample-shop', 'categoryId': bundledId, 'revision': 1}]),
    );
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final updates = <({String sql, List<Object?> values, Object? transactionId})>[];
    var withRule = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules') && withRule) return [
            {'normalized_key': 'sample shop', 'account_id': null, 'category_id': ruleId, 'origin': 'userWritten'},
          ];
          return <Map<String, Object?>>[];
        case 'execute': return sql.startsWith('BEGIN') ? {'transactionId': 1} : null;
        case 'update':
          updates.add((sql: sql, values: List<Object?>.from(args?['arguments'] as List? ?? []),
            transactionId: args?['transactionId']));
          return 1;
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
        merchantLabel: 'Sample Shop',
        amount: MinorUnitMoney(minorUnits: -1250, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 2),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry, merchantCatalog: merchantCatalog), child: const Text('Open'))))));
    Future<void> confirm() async {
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
    }
    await confirm();
    expect(updates, hasLength(2));
    expect(updates.first.sql, contains('selected_treatment'));
    expect(updates.last.sql, contains('automatic_category_id'));
    expect(updates.last.values, contains(bundledId));
    expect(updates.first.transactionId, isNotNull);
    expect(updates.last.transactionId, updates.first.transactionId);
    updates.clear();
    withRule = true;
    await confirm();
    expect(updates.last.values, contains(ruleId));
    expect(updates.last.transactionId, updates.first.transactionId);
  });
}
