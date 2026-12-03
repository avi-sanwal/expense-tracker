import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('notification correction counts only in the confirmed month', (
    tester,
  ) async {
    // Large asset strings are decoded in an isolate outside widget fake time.
    await tester.runAsync(
      () => rootBundle.loadString(BuiltInCategoryCatalog.assetPath),
    );
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    const id = 'b797b705-2560-415d-839a-d6c690cb7d4c';
    final capture = DateTime.utc(2026, 2, 12, 10, 30);
    final row = <String, Object?>{
      'id': id,
      'source': 'notification',
      'captured_at': capture.toIso8601String(),
      'merchant_label': 'Sample Notification Shop',
      'needs_review': 1,
      'possible_duplicate': 0,
    };
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) {
            return [Map<String, Object?>.of(row)];
          }
          return <Map<String, Object?>>[];
        case 'update':
          final update = RegExp(r'^UPDATE ledger_entries SET (.+) WHERE (.+)$')
              .firstMatch(sql);
          if (update == null) throw StateError('Unexpected database update.');
          final values = args!['arguments'] as List;
          var index = 0;
          final changes = <String, Object?>{};
          for (final assignment in update.group(1)!.split(',')) {
            final parts = assignment.split('=');
            final column = parts.first.replaceAll('"', '').trim();
            final value = parts.last.trim().toUpperCase();
            switch (value) {
              case '?':
                changes[column] = values[index++];
              case 'NULL':
                changes[column] = null;
              default:
                throw StateError('Unexpected update value expression.');
            }
          }
          expect(values[index], id, reason: 'the next argument selects the entry');
          row.addAll(changes);
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });

    final repository = LedgerRepository(await AppDatabase.instance.database);
    final entry = (await repository.entries()).single;
    expect(entry.observation.amount, isNull);
    expect(entry.observation.sourceDate, isNull);
    expect(entry.observation.capturedAt, capture);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showTransactionDetailsSheet(context, entry),
            child: const Text('Open notification'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open notification'));
    await tester.pumpAndSettle();

    expect(find.text('Transaction details'), findsOneWidget);
    expect(find.text('Source: Notification'), findsOneWidget);
    final amount = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == 'Amount (INR)',
    );
    expect(amount, findsOneWidget);
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '24.51');
    final setReportDate = find.text('Set report date');
    await tester.ensureVisible(setReportDate);
    await tester.pumpAndSettle();
    await tester.tap(setReportDate.hitTestable());
    await tester.pumpAndSettle();
    final picker = find.byType(DatePickerDialog);
    final localizations = MaterialLocalizations.of(tester.element(picker));
    await tester.tap(find.byTooltip(localizations.inputDateModeButtonLabel));
    await tester.pumpAndSettle();
    final reportDay = DateTime(2026, 1, 15);
    await tester.enterText(
      find.descendant(of: picker, matching: find.byType(TextField)),
      localizations.formatCompactDate(reportDay),
    );
    await tester.tap(find.descendant(
      of: picker,
      matching: find.text(localizations.okButtonLabel),
    ));
    await tester.pumpAndSettle();

    final treatment = find.byKey(const Key('ledger-treatment'));
    await tester.ensureVisible(treatment);
    await tester.pumpAndSettle();
    await tester.tap(treatment.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Expense').hitTestable().last);
    await tester.pumpAndSettle();
    final save = find.text('Save and mark reviewed');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Transaction details'), findsNothing);

    expect(row['confirmed_amount_minor_units'], -2451);
    expect(row['confirmed_currency_code'], 'INR');
    expect(row['confirmed_currency_precision'], 2);
    expect(row['confirmed_report_date'], '2026-01-15');
    final reloaded = (await repository.entries()).single;
    expect(reloaded.observation.amount, isNull);
    expect(reloaded.observation.sourceDate, isNull);
    expect(reloaded.observation.sourceDatePrecision, isNull);
    expect(reloaded.observation.capturedAt, capture);
    expect(reloaded.observation.provenance.source, entry.observation.provenance.source);
    expect(reloaded.needsReview, isFalse);

    LedgerSpendingReport reportFor(int month) => LedgerSpendingReport.forPeriod(
      [reloaded],
      startDate: DateTime(2026, month),
      endDateExclusive: DateTime(2026, month + 1),
    );
    final january = reportFor(1).expensesByCurrency;
    expect(january.keys.single, (currencyCode: 'INR', currencyPrecision: 2));
    expect(january.values.single.totalMinorUnits, BigInt.from(2451));
    expect(january.values.single.expenses.single.entry.id, id);
    expect(reportFor(2).expensesByCurrency, isEmpty);
  });
}
