import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

class _ReadyModel extends OfflineModelService {
  @override
  bool get ready => true;
  @override
  bool get busy => false;
}

void main() {
  testWidgets('category review survives an unrelated save until Uncategorized is chosen', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final model = _ReadyModel();
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    var marked = true;
    var override = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_categories')) return [
            for (final category in catalog.categories)
              {'id': category.uuid, 'name': category.primaryName,
                'primary_label': category.primaryLabel,
                'reporting_label_override': null, 'is_builtin': 1},
          ];
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('UPDATE ledger_entries')) {
            final set = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
                .firstMatch(sql)!.group(1)!;
            if (set.contains('category_needs_review')) {
              expect(sql, contains('AND category_needs_review = ?'));
              marked = false;
              override = true;
            }
            return 1;
          }
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previous;
      model.dispose();
    });

    LedgerEntry current() => LedgerEntry(
      id: 'entry', categoryNeedsReview: marked, hasCategoryOverride: override,
      userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(
        merchantLabel: 'Sample Books',
        amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => showTransactionDetailsSheet(context, current(),
        offlineModel: model, allowOnDeviceSuggestion: () async => true), child: const Text('Open'))))));
    Future<void> tapVisible(String label) async {
      final finder = find.text(label);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    const reason = 'Review category: the live merchant category is not available in this app version. Choose a category and save.';
    await tapVisible('Open');
    expect(find.text(reason), findsOneWidget);
    expect(find.text('Suggest on device'), findsNothing);
    await tapVisible('Save changes');
    expect(marked, isTrue);
    await tapVisible('Open');
    expect(find.text(reason), findsOneWidget);
    expect(find.text('Suggest on device'), findsNothing);
    await tapVisible('Category: Uncategorized');
    await tapVisible('Uncategorized');
    await tapVisible('Save changes');
    expect(marked, isFalse);
    expect(override, isTrue);
    await tapVisible('Open');
    expect(find.text(reason), findsNothing);
    expect(find.text('Category: Uncategorized'), findsOneWidget);
  });
}
