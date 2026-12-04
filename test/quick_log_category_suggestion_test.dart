import 'dart:convert';
import 'dart:io';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/ui/widgets/quick_log_sheet.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categorisation/expense_category_resolver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  test('trusted MCC cannot be resolved without its map', () {
    expect(() => resolveExpenseCategory(
      treatment: LedgerEntryTreatment.expense,
      selectedCategoryId: null,
      merchantKey: null,
      accountId: null,
      approvedRules: const [],
      applicableBundledCategoryIds: const [],
      sourceMcc: TrustedSourceMcc('5411'),
      mccMap: null,
    ), throwsArgumentError);
  });

  testWidgets('manual expense saves local automatic and explicit categories separately', (tester) async {
    const categoryId = 'a2ec940d-2627-4951-9263-65035bd72a84';
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    final inserts = <Map<String, Object?>>[];
    final ruleReads = <Object?>[];
    final insertTransactions = <Object?>[];
    var includeRule = true;
    final builtIns = BuiltInCategoryCatalog.fromJsonString(
      File(BuiltInCategoryCatalog.assetPath).readAsStringSync());
    final bundledId = builtIns.categories.first.uuid;
    final catalog = BundledMerchantCatalog.fromJsonStrings(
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
    var transactionId = 0;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) {
            ruleReads.add(args['transactionId']);
            return includeRule ? [
              {'normalized_key': 'sample shop', 'account_id': null, 'category_id': categoryId, 'origin': 'userWritten'},
            ] : [];
          }
          if (sql.contains('FROM ledger_categories')) return [
            {'id': categoryId, 'name': 'Sample category', 'primary_label': 'Other', 'is_builtin': 0},
          ];
          return <Map<String, Object?>>[];
        case 'insert':
          if (sql.startsWith('INSERT INTO ledger_entries')) {
            insertTransactions.add(args['transactionId']);
            final match = RegExp(r'\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)').firstMatch(sql)!;
            final columns = match.group(1)!.split(',').map((column) => column.trim()).toList();
            final tokens = match.group(2)!.split(',');
            final values = args['arguments'] as List;
            var index = 0;
            inserts.add({for (var i = 0; i < columns.length; i++)
              columns[i]: tokens[i].trim().toUpperCase() == 'NULL' ? null : values[index++]});
          }
          return 1;
        case 'execute':
          return sql.startsWith('BEGIN') ? {'transactionId': ++transactionId} : null;
        default: throw StateError('Unexpected operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previous;
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () => showQuickLogSheet(context, merchantCatalog: catalog), child: const Text('Open'),
    )))));

    Future<void> openAndFill() async {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, 'Merchant / Description'), 'Sample shop');
      await tester.enterText(find.widgetWithText(TextFormField, 'Amount (₹)'), '10');
    }

    Future<void> tapVisible(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    includeRule = false;
    await openAndFill();
    await tapVisible('Save Manual Entry');
    expect(inserts.last['automatic_category_id'], bundledId);
    expect(inserts.last['category_override'], 0);
    inserts.clear();
    ruleReads.clear();
    insertTransactions.clear();
    includeRule = true;
    await openAndFill();
    await tapVisible('Save Manual Entry');
    expect(inserts.single['automatic_category_id'], categoryId);
    expect(inserts.single['selected_category_id'], isNull);
    expect(inserts.single['category_override'], 0);
    expect(insertTransactions.single, isNotNull);
    expect(ruleReads.single, insertTransactions.single);

    await openAndFill();
    await tapVisible('Suggest category');
    expect(find.textContaining('Sample category'), findsWidgets);
    await tapVisible('Save Manual Entry');
    expect(inserts.last['automatic_category_id'], categoryId);
    expect(inserts.last['selected_category_id'], isNull);
    expect(inserts.last['category_override'], 0);

    await openAndFill();
    final semantics = tester.ensureSemantics();
    try {
      await tapVisible('Suggest category');
      expect(find.ancestor(
        of: find.text('Suggested category: Sample category'),
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.liveRegion == true,
        ),
      ), findsWidgets);
      await tapVisible('Use suggestion');
      expect(find.ancestor(
        of: find.text('Selected category: Sample category'),
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.liveRegion == true,
        ),
      ), findsWidgets);
    } finally {
      semantics.dispose();
    }
    await tapVisible('Save Manual Entry');
    expect(inserts.last['automatic_category_id'], categoryId);
    expect(inserts.last['selected_category_id'], categoryId);
    expect(inserts.last['category_override'], 1);
    expect(inserts.last['selected_treatment'], 'expense');

    await openAndFill();
    await tapVisible('Suggest category');
    await tapVisible('Use suggestion');
    await tapVisible('Clear category');
    expect(find.text('Selected category: Uncategorized'), findsOneWidget);
    await tapVisible('Save Manual Entry');
    expect(inserts.last['automatic_category_id'], categoryId);
    expect(inserts.last['selected_category_id'], isNull);
    expect(inserts.last['category_override'], 1);

    await openAndFill();
    await tapVisible('Suggest category');
    await tapVisible('Use suggestion');
    await tester.enterText(find.widgetWithText(TextFormField, 'Merchant / Description'), 'Different shop');
    await tapVisible('Save Manual Entry');
    expect(inserts.last['automatic_category_id'], isNull);
    expect(inserts.last['selected_category_id'], isNull);
    expect(inserts.last['category_override'], 0);

    await openAndFill();
    await tester.enterText(find.widgetWithText(TextFormField, 'Merchant / Description'), 'Unknown shop');
    await tapVisible('Suggest category');
    expect(find.text('No category suggestion available.'), findsOneWidget);
    await tapVisible('Save Manual Entry');
    expect(inserts.last['automatic_category_id'], isNull);
    expect(inserts.last['selected_category_id'], isNull);
    expect(inserts.last['category_override'], 0);
  });
}
