import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('stored refund reduces dashboard and appears in its original category', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final catalog = installLedgerCategoryAsset();
    final categoryA = catalog.categories.first;
    final categoryB = catalog.categories.firstWhere((item) => item.primaryLabel != categoryA.primaryLabel);
    final now = DateTime.now();
    String day(DateTime value) => '${value.year.toString().padLeft(4, '0')}-'
        '${value.month.toString().padLeft(2, '0')}-01';
    Map<String, Object?> entry(String id, int amount, DateTime date, String treatment,
        String name, String? category) => {
      'id': id, 'minor_units': amount, 'currency_code': 'INR', 'currency_precision': 2,
      'source_date': day(date), 'source_date_precision': 'calendarDate', 'source': 'manual',
      'merchant_label': name, 'selected_treatment': treatment,
      'selected_category_id': category, 'category_override': category == null ? 0 : 1,
      'needs_review': 0, 'possible_duplicate': 0,
    };
    final entries = [
      entry('purchase', -10000, DateTime(now.year, now.month - 1), 'expense', 'Previous purchase', categoryA.uuid),
      entry('refund', 8000, now, 'refund', 'Sample refund', null),
      entry('other', -3000, now, 'expense', 'Current purchase', categoryB.uuid),
    ];
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    final snapshotReads = <String, Object?>{};
    var nextTransaction = 0;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++nextTransaction};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM targets')) return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) {
            snapshotReads['entries'] = args?['transactionId'];
            return entries;
          }
          if (sql.contains('FROM ledger_refund_links')) {
            snapshotReads['refunds'] = args?['transactionId'];
            return [{'refund_entry_id': 'refund', 'expense_entry_id': 'purchase', 'component_kind': null}];
          }
          if (sql.contains('FROM ledger_categories')) {
            snapshotReads['categories'] = args?['transactionId'];
            return [for (final category in [categoryA, categoryB]) {
              'id': category.uuid, 'name': category.primaryName,
              'primary_label': category.primaryLabel, 'is_builtin': 1,
              'reporting_label_override': null,
            }];
          }
          return <Map<String, Object?>>[];
        default: throw StateError('Unexpected database operation: ${call.method} $sql');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
      databaseFactory = previousFactory;
    });

    await tester.pumpWidget(const MaterialApp(home: AppShell()));
    await tester.pumpAndSettle();
    expect(snapshotReads['entries'], isNotNull);
    expect(snapshotReads['refunds'], snapshotReads['entries']);
    expect(snapshotReads['categories'], snapshotReads['entries']);
    final card = find.ancestor(of: find.text('Monthly Expense Target'), matching: find.byType(Card));
    expect(find.descendant(of: card, matching: find.textContaining('-\u20b950')), findsOneWidget);

    await tester.tap(find.text('Reports'));
    await tester.pumpAndSettle();
    final header = find.text('Confirmed expenses \u00b7 INR');
    final reportCard = find.ancestor(of: header, matching: find.byType(Card));
    expect(find.descendant(of: reportCard, matching: find.text('-\u20b950')), findsOneWidget);
    final chart = tester.widget<PieChart>(find.byType(PieChart));
    expect(chart.data.sections, hasLength(1));
    expect(chart.data.sections.single.value, greaterThan(0));
    final groupChip = find.text('${categoryA.primaryLabel}: -\u20b980');
    await tester.ensureVisible(groupChip);
    await tester.pumpAndSettle();
    await tester.tap(groupChip);
    await tester.pumpAndSettle();
    final categoryChip = find.byKey(ValueKey('report-category-${categoryA.uuid}'));
    await tester.ensureVisible(categoryChip);
    await tester.pumpAndSettle();
    await tester.tap(categoryChip);
    await tester.pumpAndSettle();
    final refund = find.text('Sample refund');
    await tester.scrollUntilVisible(refund, 100);
    final refundRow = find.ancestor(of: refund, matching: find.byType(ListTile));
    expect(find.descendant(of: refundRow, matching: find.text('-\u20b980')), findsOneWidget);
    expect(find.descendant(of: refundRow, matching: find.textContaining('Refund')), findsOneWidget);
  });
}
