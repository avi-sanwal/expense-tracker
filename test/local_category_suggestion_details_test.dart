import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

class _LocalModel extends OfflineModelService {
  int calls = 0;
  @override
  bool get ready => true;
  @override
  bool get busy => false;
  @override
  Future<String> generate(String prompt, {Map<String, Object?>? schema, int maxTokens = 256}) async {
    calls++;
    return '{"category":"c0"}';
  }
}

void main() {
  testWidgets('suggestion requires Apply and Save and rejects a stale category', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final model = _LocalModel();
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var writes = 0;
    var storedOverride = 0;
    String? storedAutomaticCategory;
    var lookupReady = false;
    var checkingSaveEligibility = false;
    final transactionalReads = <String>{};
    var expectModelGuard = true;
    String? expectedCategory = catalog.categories.first.uuid;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      final values = List<Object?>.from(args['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences') || sql.contains('FROM ledger_category_rules')) {
            if (checkingSaveEligibility) {
              expect(args['transactionId'], 1);
              transactionalReads.add(sql.contains('FROM app_preferences')
                  ? 'preferences' : 'rules');
            }
            return <Map<String, Object?>>[];
          }
          if (sql.contains('FROM ledger_categories')) return [
            for (final category in catalog.categories)
              {'id': category.uuid, 'name': category.primaryName, 'primary_label': category.primaryLabel,
                'reporting_label_override': null, 'is_builtin': 1},
          ];
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('UPDATE ledger_entries')) {
            writes++;
            expect(sql.contains('automatic_category_id IS NULL'), expectModelGuard);
            if (expectModelGuard) expect(args['transactionId'], 1);
            final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            var count = 0;
            int? nextOverride;
            String? nextCategory;
            for (final assignment in assignments) {
              final parts = assignment.split('=');
              if (parts.last.trim() == '?') {
                final value = values[count++];
                if (parts.first.trim() == 'category_override') nextOverride = value as int;
                if (parts.first.trim() == 'selected_category_id') nextCategory = value as String?;
              }
            }
            final whereValues = values.sublist(count);
            if (whereValues[4] != storedOverride) return 0;
            if (sql.contains('automatic_category_id IS NULL') && storedAutomaticCategory != null) return 0;
            expect(nextCategory, expectedCategory);
            storedOverride = nextOverride!;
            return 1;
          }
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; model.dispose(); });
    final entry = LedgerEntry(id: 'entry', userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(merchantLabel: 'Sample Books',
        amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual)));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, entry, offlineModel: model,
        allowOnDeviceSuggestion: () async => lookupReady,
        allowOnDeviceSuggestionInTransaction: (transaction) async {
          checkingSaveEligibility = true;
          try {
            await transaction.query('app_preferences');
            await transaction.query('ledger_category_rules');
            return lookupReady;
          } finally {
            checkingSaveEligibility = false;
          }
        }), child: const Text('Open'))))));
    Future<void> tapVisible(String label) async {
      final finder = find.text(label);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tapVisible('Open');
    await tapVisible('Suggest on device');
    expect(model.calls, 0);
    expect(find.text('Review the available live merchant lookup first.'), findsOneWidget);
    lookupReady = true;
    await tapVisible('Suggest on device');
    expect(model.calls, 1);
    expect(find.text('Review category suggestion'), findsOneWidget);
    expect(writes, 0);
    await tapVisible('Apply');
    expect(writes, 0);
    expect(find.text('Category: ${catalog.categories.first.primaryName}'), findsOneWidget);
    lookupReady = false;
    await tapVisible('Save changes');
    expect(writes, 0);
    expect(transactionalReads, {'preferences', 'rules'});
    expect(find.text('This transaction changed. Close and reopen its details.'), findsOneWidget);
    lookupReady = true;
    storedAutomaticCategory = catalog.categories.last.uuid;
    await tapVisible('Save changes');
    expect(find.text('This transaction changed. Close and reopen its details.'), findsOneWidget);
    expect(storedOverride, 0);
    storedAutomaticCategory = null;
    await tapVisible('Save changes');
    expect(storedOverride, 1);
    expect(writes, 2);
    expect(find.text('Transaction details'), findsNothing);

    for (final selection in ['uncategorized', 'named', 'automatic']) {
      storedOverride = 0;
      storedAutomaticCategory = null;
      lookupReady = true;
      await tapVisible('Open');
      await tapVisible('Suggest on device');
      await tapVisible('Apply');
      if (selection == 'automatic') {
        await tapVisible('Use automatic category');
      } else {
        await tapVisible('Category: ${catalog.categories.first.primaryName}');
        if (selection == 'named') {
          await tester.enterText(find.widgetWithText(TextField, 'Search categories'),
              catalog.categories.first.primaryName);
          await tester.pumpAndSettle();
        }
        final categoryRow = find.widgetWithText(ListTile, selection == 'named'
            ? catalog.categories.first.primaryName : 'Uncategorized');
        expect(categoryRow, findsOneWidget);
        await tester.ensureVisible(categoryRow);
        await tester.tap(categoryRow);
        await tester.pumpAndSettle();
      }
      lookupReady = false;
      storedAutomaticCategory = catalog.categories.last.uuid;
      expectModelGuard = false;
      expectedCategory = selection == 'named' ? catalog.categories.first.uuid : null;
      await tapVisible('Save changes');
      expect(find.text('Transaction details'), findsNothing);
      expect(storedOverride, selection == 'automatic' ? 0 : 1);
    }
  });
}
