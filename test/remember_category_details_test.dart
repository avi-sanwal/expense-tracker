import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('rule replacement requires confirmation and keeps the saved transaction separate', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final chosen = catalog.categories[0];
    final previousCategory = catalog.categories[1];
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    var ruleCategory = previousCategory.uuid;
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
          if (sql.contains('FROM ledger_categories')) return [
            for (final item in catalog.categories) {'id': item.uuid, 'name': item.primaryName,
              'primary_label': item.primaryLabel, 'is_builtin': 1},
          ];
          if (sql.contains('FROM ledger_accounts')) return [{
            'id': 'account-1', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Everyday',
          }];
          if (sql.contains('FROM ledger_category_rules')) return [{
            'normalized_key': 'sample merchant', 'account_id': 'account-1',
            'category_id': ruleCategory, 'origin': 'userWritten',
          }, {
            'normalized_key': 'sample merchant', 'account_id': null,
            'category_id': previousCategory.uuid, 'origin': 'userWritten',
          }];
          if (sql.contains('FROM ledger_entries')) return [{
            'id': 'entry', 'source': 'manual', 'merchant_label': 'Sample merchant',
            'selected_treatment': 'expense', 'selected_category_id': chosen.uuid,
            'selected_account_id': 'account-1',
            'category_override': 1, 'needs_review': 0, 'possible_duplicate': 0,
          }];
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('UPDATE ledger_category_rules')) {
            final values = args['arguments'] as List;
            if (!values.contains(ruleCategory)) return 0;
            expect(values, contains('account-1'));
            ruleCategory = values.first as String;
            writes++;
            return 1;
          }
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previousFactory; });
    LedgerEntry makeEntry(String merchant) => LedgerEntry(id: 'entry', userSelectedAccountId: 'account-1', userSelectedTreatment: LedgerEntryTreatment.expense,
      userSelectedCategoryId: chosen.uuid,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        merchantLabel: merchant, provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual)));
    var entry = makeEntry('Sample merchant');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry), child: const Text('Open'))))));
    Future<void> tap(String label) async {
      final finder = find.text(label).last;
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tap('Open');
    await tap('Remember category for this merchant');
    expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Only for this account')).value, isTrue);
    await tap('Continue');
    expect(find.text('Replace existing rule?'), findsOneWidget);
    await tap('Cancel');
    expect(writes, 0);
    expect(ruleCategory, previousCategory.uuid);
    await tap('Remember category for this merchant');
    await tap('Continue');
    ruleCategory = 'changed-concurrently';
    await tap('Replace');
    expect(writes, 0);
    expect(find.text('The transaction or rule changed. Reopen details and try again.'), findsOneWidget);
    ruleCategory = previousCategory.uuid;
    await tap('Remember category for this merchant');
    await tap('Continue');
    await tap('Replace');
    expect(ruleCategory, chosen.uuid);
    expect(writes, 1);
    expect(find.text('Category rule saved on this device.'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Close'));
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    entry = makeEntry('person@bank');
    await tap('Open');
    await tap('Remember category for this merchant');
    expect(find.text('This merchant cannot be used for a local rule.'), findsOneWidget);
    expect(writes, 1);
  });
}
