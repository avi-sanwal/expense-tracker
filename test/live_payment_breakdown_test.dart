import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('saving a matched payment breakdown updates dashboard review', (
    tester,
  ) async {
    await HeuristicCategoriser.loadFromAsset();
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final day = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-01';
    const outgoingId = 'a2ec940d-2627-4951-9263-65035bd72a84';
    const incomingId = 'b2ec940d-2627-4951-9263-65035bd72a84';
    const editableId = 'c2ec940d-2627-4951-9263-65035bd72a84';
    Map<String, Object?> entry(String id, int units, String label) => {
      'id': id,
      'source': 'manual',
      'minor_units': units,
      'currency_code': 'INR',
      'currency_precision': 2,
      'source_date': day,
      'source_date_precision': 'calendarDate',
      'merchant_label': label,
      'selected_treatment': 'transfer',
      'needs_review': 0,
      'possible_duplicate': 0,
    };
    final outgoing = entry(outgoingId, -10000, 'Sample Loan Payment');
    final incoming = entry(incomingId, 10000, 'Sample Transfer Peer');
    final editable = entry(editableId, -20000, 'Sample Unlinked Payment');
    final link = {
      'outgoing_entry_id': outgoingId,
      'incoming_entry_id': incomingId,
    };
    final components = <Map<String, Object?>>[];
    final writeTransactions = <int?>[];
    int? transaction;
    var nextTransaction = 0;
    var committedWrites = false;
    var savedCorrection = false;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_stream');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(notificationChannel, (_) async => null);
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      final values = args['arguments'] as List? ?? const [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) {
            expect(transaction, isNull);
            return {'transactionId': transaction = ++nextTransaction};
          }
          if (sql == 'COMMIT' && writeTransactions.contains(transaction)) {
            committedWrites = true;
          }
          if (sql == 'COMMIT' || sql == 'ROLLBACK') transaction = null;
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          if (sql.contains('FROM ledger_payment_components AS component')) {
            return [for (final row in components) {
              ...row,
              'effective_minor_units': -10000,
              'effective_currency_code': 'INR',
              'effective_currency_precision': 2,
            }];
          }
          if (sql.contains('FROM ledger_payment_components')) {
            expect(values, [outgoingId]);
            return components.map(Map<String, Object?>.of).toList();
          }
          if (sql.contains('confirmed_savings_counterparty_id IS NOT NULL')) return <Map<String, Object?>>[];
          if (sql.contains('FROM ledger_entries')) {
            return values.isEmpty ? [outgoing, incoming, editable] : [outgoing];
          }
          if (sql.contains('FROM ledger_transfers')) return [link];
          return <Map<String, Object?>>[];
        case 'insert':
          if (sql.contains('INTO ledger_payment_components')) {
            expect(transaction, isNotNull);
            expect(args['transactionId'], transaction);
            writeTransactions.add(transaction);
            final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!
                .split(',').map((column) => column.trim()).toList();
            components.add({for (var i = 0; i < columns.length; i++) columns[i]: values[i]});
            return 1;
          }
          throw StateError('Unexpected insert: $sql');
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_payment_components')) {
            expect(transaction, isNotNull);
            expect(args['transactionId'], transaction);
            expect(values, [outgoingId]);
            final count = components.length;
            components.clear();
            return count;
          }
          if (sql.startsWith('UPDATE ledger_entries') && values.contains(editableId)) {
            expect(values, contains(-21000));
            savedCorrection = true;
            editable['confirmed_amount_minor_units'] = -21000;
            editable['confirmed_currency_code'] = 'INR';
            editable['confirmed_currency_precision'] = 2;
            return 1;
          }
          throw StateError('Unexpected update: $sql');
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
      databaseFactory = previousFactory;
    });

    await tester.pumpWidget(const MaterialApp(home: AppShell()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Sample Loan Payment'), 100);
    await tester.tap(find.text('Sample Loan Payment'));
    await tester.pumpAndSettle();
    final breakdown = find.text('Payment breakdown');
    await tester.ensureVisible(breakdown);
    await tester.tap(breakdown);
    await tester.pumpAndSettle();
    for (final (label, value) in [
      ('Principal', '50'), ('Interest', '2'), ('Fees', '1.25'),
    ]) {
      await tester.enterText(find.widgetWithText(TextField, label), value);
    }
    await tester.tap(find.text('Save breakdown'));
    await tester.pumpAndSettle();
    if (find.byTooltip('Close').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    }
    expect(components, hasLength(3));
    expect({for (final row in components) row['kind']: row['minor_units']},
        {'principal': -5000, 'interest': -200, 'fee': -125});
    expect(components.every((row) => row['entry_id'] == outgoingId), isTrue);
    expect(writeTransactions.toSet(), hasLength(1));
    expect(committedWrites, isTrue);
    expect(outgoing['minor_units'], -10000);
    expect(link, {'outgoing_entry_id': outgoingId, 'incoming_entry_id': incomingId});

    final target = find.text('Monthly Expense Target');
    await tester.scrollUntilVisible(target, -100);
    final card = find.ancestor(of: target, matching: find.byType(Card));
    expect(find.descendant(of: card, matching: find.textContaining(RegExp(r'\b3\.25\s*/'))), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Needs Review (2)'), 100);
    await tester.scrollUntilVisible(find.text('Sample Loan Payment'), 100);
    expect(find.textContaining('Unresolved payment: -\u20b946.75'), findsOneWidget);
    expect(find.textContaining('Matched transfer'), findsWidgets);

    await tester.tap(find.text('Sample Loan Payment'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Payment breakdown'));
    await tester.tap(find.text('Payment breakdown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Payment breakdown removed.'), findsOneWidget);
    expect(components, isEmpty);
    expect(find.textContaining('Unresolved payment:'), findsNothing);
    expect(find.textContaining('Matched transfer'), findsWidgets);
    expect(link, {'outgoing_entry_id': outgoingId, 'incoming_entry_id': incomingId});

    await tester.scrollUntilVisible(find.text('Sample Unlinked Payment'), 100);
    await tester.tap(find.text('Sample Unlinked Payment'));
    await tester.pumpAndSettle();
    final amount = find.byKey(const Key('ledger-confirmed-amount'));
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '210');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Payment breakdown'));
    await tester.tap(find.text('Payment breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Save breakdown'), findsNothing);
    expect(find.textContaining(RegExp(r'Save.*first', caseSensitive: false)), findsOneWidget);
    expect(tester.widget<EditableText>(
      find.descendant(of: amount, matching: find.byType(EditableText)),
    ).controller.text, '210');
    final save = find.text('Save changes');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(savedCorrection, isTrue);
    expect(editable['confirmed_amount_minor_units'], -21000);
  });
}
