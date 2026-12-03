import 'dart:convert';

import 'package:expense_log_app/main.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/import_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

final class _SampleFile extends PlatformFile {
  _SampleFile(this.statementRow);

  final String statementRow;

  @override
  String get name => 'statement.csv';

  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(utf8.encode(
    'Date,Description,Debit (INR),Credit (INR),Product Type,RRN\n'
    '$statementRow\n',
  ));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _SamplePicker extends FilePickerPlatform {
  String statementRow = '';

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _SampleFile(statementRow);
}

void main() {
  testWidgets('an imported IMPS pair stays out of spending until unlinked and corrected', (
    tester,
  ) async {
    await HeuristicCategoriser.loadFromAsset();
    installLedgerCategoryAsset();
    final now = DateTime.now();
    final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-01';
    const reference = '812345670123';
    const accountA = 'bef23719-2d1d-41c0-a18b-e574285182a7';
    const accountB = '61fd340f-b983-4d70-a018-6b584864fef8';
    final picker = _SamplePicker();
    final previousPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previousPicker);

    const channel = MethodChannel('com.tekartik.sqflite');
    const notifications = MethodChannel('com.expenselog/notifications_stream');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    final entries = <Map<String, Object?>>[];
    final links = <Map<String, Object?>>[];
    final entryIdsRead = <Object?>[];
    var entryStart = 0;
    var linkStart = 0;
    var transactionId = 0;
    messenger.setMockMethodCallHandler(notifications, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          if (sql.contains('FROM ledger_accounts')) {
            return [
              {'id': accountA, 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Sample A'},
              {'id': accountB, 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Sample B'},
            ];
          }
          if (sql.contains('FROM ledger_entries')) {
            final rows = sql.contains('confirmed_savings_counterparty_id IS NOT NULL')
                ? entries.where((row) => row['confirmed_savings_counterparty_id'] != null)
                : sql.contains('WHERE id = ?')
                ? entries.where((row) => row['id'] == values.first)
                : entries;
            entryIdsRead.addAll(rows.map((row) => row['id']));
            return rows.map((row) => Map<String, Object?>.of(row)).toList();
          }
          if (sql.contains('FROM ledger_transfers')) {
            return links.map((row) => Map<String, Object?>.of(row)).toList();
          }
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) {
            entryStart = entries.length;
            linkStart = links.length;
            return {'transactionId': ++transactionId};
          }
          if (sql == 'ROLLBACK') {
            entries.removeRange(entryStart, entries.length);
            links.removeRange(linkStart, links.length);
          }
          return null;
        case 'insert':
          final insert = RegExp(
            r'^INSERT(?: OR \w+)? INTO (\w+)\s*\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)',
            caseSensitive: false,
          ).firstMatch(sql);
          switch (insert?.group(1)) {
            case 'ledger_entries':
              entries.add(_insertRow(insert!, values));
              break;
            case 'ledger_transfers':
              links.add(_insertRow(insert!, values));
              break;
          }
          return 1;
        case 'update':
          if (sql.startsWith('DELETE FROM ledger_transfers')) {
            final before = links.length;
            links.removeWhere((row) => row['outgoing_entry_id'] == values[0] &&
                row['incoming_entry_id'] == values[1]);
            return before - links.length;
          }
          final update = RegExp(r'^UPDATE ledger_entries SET (.+?) WHERE ').firstMatch(sql);
          if (update == null) throw StateError('Unexpected database update.');
          var index = 0;
          final changes = <String, Object?>{};
          for (final assignment in update.group(1)!.split(',')) {
            final parts = assignment.split('=');
            final column = parts.first.replaceAll('"', '').trim();
            switch (parts.last.trim().toUpperCase()) {
              case '?': changes[column] = values[index++];
              case 'NULL': changes[column] = null;
              default: throw StateError('Unexpected update value expression.');
            }
          }
          entries.singleWhere((row) => row['id'] == values[index]).addAll(changes);
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(notifications, null);
      databaseFactory = previousFactory;
    });

    Future<void> importStatement(String statementRow, String accountLabel) async {
      picker.statementRow = statementRow;
      await tester.pumpWidget(const SizedBox.shrink());
      var imported = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ImportScreen(onImported: () => imported = true)),
      ));
      await tester.tap(find.text('Choose CSV or Excel File'));
      await tester.pumpAndSettle();
      final account = find.text('Unassigned');
      await tester.scrollUntilVisible(account, 150);
      await tester.ensureVisible(account);
      await tester.pumpAndSettle();
      await tester.tap(account.hitTestable());
      await tester.pumpAndSettle();
      final option = find.text(accountLabel).hitTestable();
      await tester.tap(option);
      await tester.pumpAndSettle();
      final commit = find.text('Import 1 transaction');
      await tester.scrollUntilVisible(commit, 150);
      await tester.ensureVisible(commit);
      await tester.pumpAndSettle();
      await tester.tap(commit.hitTestable());
      await tester.pumpAndSettle();
      expect(imported, isTrue);
    }

    await importStatement(
      '$day,Sample debit,24.51,,IMPS,$reference',
      'Sample A · bankSavings',
    );
    expect(entries, hasLength(1));
    final debit = entries.single;
    expect(debit['selected_account_id'], accountA);
    expect(debit['minor_units'], -2451);
    expect(debit['source_date'], day);
    expect(debit['source_reference_kind'], 'impsRrn');
    expect(debit['source_reference'], reference);
    expect(links, isEmpty);
    debit['selected_treatment'] = 'transfer';
    debit['needs_review'] = 0;
    entryIdsRead.clear();

    await importStatement(
      '$day,Sample credit,,24.51,IMPS,$reference',
      'Sample B · bankSavings',
    );
    expect(entries, hasLength(2));
    final credit = entries.last;
    expect(credit['selected_account_id'], accountB);
    expect(credit['minor_units'], 2451);
    expect(credit['source_date'], debit['source_date']);
    expect(credit['source_reference_kind'], 'impsRrn');
    expect(credit['source_reference'], reference);
    expect(entryIdsRead, contains(debit['id']));
    expect(links, [
      {'outgoing_entry_id': debit['id'], 'incoming_entry_id': credit['id']},
    ]);

    Map<String, Object?> sourceFields(Map<String, Object?> row) => {
      for (final key in [
        'id', 'minor_units', 'currency_code', 'currency_precision', 'source',
        'source_date', 'source_date_precision', 'source_civil_date',
        'source_reference', 'source_reference_kind', 'captured_at', 'merchant_label',
      ]) key: row[key],
    };
    final originalEvidence = entries.map(sourceFields).toList();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const MaterialApp(home: AppShell()));
    await tester.pumpAndSettle();

    Future<void> expectMonthlySpending(String amount) async {
      final title = find.text('Monthly Expense Target');
      await tester.scrollUntilVisible(title, -150, scrollable: find.byType(Scrollable).first);
      final card = find.ancestor(of: title, matching: find.byType(Card));
      expect(find.descendant(of: card, matching: find.textContaining('$amount /')), findsOneWidget);
    }

    final debitTile = find.widgetWithText(ListTile, 'Sample debit');
    Future<void> revealDebit() async {
      await tester.scrollUntilVisible(debitTile, 150, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(debitTile);
      await tester.pumpAndSettle();
    }

    await expectMonthlySpending('\u20b90');
    await revealDebit();
    expect(find.descendant(of: debitTile, matching: find.textContaining('Matched transfer')), findsOneWidget);
    expect(find.text('Needs Review (0)'), findsOneWidget);
    await tester.tap(debitTile.hitTestable());
    await tester.pumpAndSettle();
    final details = find.ancestor(
      of: find.text('Transaction details'), matching: find.byType(SingleChildScrollView),
    );
    expect(find.descendant(of: details, matching: find.textContaining('Sample credit')), findsOneWidget);
    expect(find.descendant(of: details, matching: find.textContaining('Sample B')), findsOneWidget);
    final unlink = find.text('Unlink transfer');
    await tester.ensureVisible(unlink);
    await tester.pumpAndSettle();
    await tester.tap(unlink.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Transaction details'), findsNothing);
    expect(links, isEmpty);
    expect(entries, hasLength(2));
    expect(debit['selected_treatment'], 'transfer');
    expect(debit['needs_review'], 0);
    expect(credit['selected_treatment'], isNull);
    await expectMonthlySpending('\u20b90');
    await revealDebit();
    expect(find.descendant(of: debitTile, matching: find.textContaining('No matched leg')), findsOneWidget);
    expect(find.descendant(of: debitTile, matching: find.textContaining('Needs review')), findsOneWidget);
    expect(find.text('Needs Review (2)'), findsOneWidget);

    await tester.tap(debitTile.hitTestable());
    await tester.pumpAndSettle();
    final treatment = find.byKey(const Key('ledger-treatment'));
    await tester.ensureVisible(treatment);
    await tester.pumpAndSettle();
    await tester.tap(treatment.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Expense').hitTestable().last);
    await tester.pumpAndSettle();
    final save = find.text('Save changes');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save.hitTestable());
    await tester.pumpAndSettle();

    await expectMonthlySpending('\u20b924.51');
    expect(debit['selected_treatment'], 'expense');
    expect(credit['selected_treatment'], isNull);
    expect(links, isEmpty);
    expect(entries.map(sourceFields).toList(), originalEvidence);
  });
}

Map<String, Object?> _insertRow(RegExpMatch insert, List<Object?> values) {
  final columns = insert.group(2)!.split(',').map((part) => part.trim());
  var valueIndex = 0;
  final row = Map<String, Object?>.fromIterables(
    columns,
    insert.group(3)!.split(',').map((part) {
      switch (part.trim().toUpperCase()) {
        case '?':
          return values[valueIndex++];
        case 'NULL':
          return null;
        default:
          throw StateError('Unexpected insert value expression.');
      }
    }),
  );
  expect(valueIndex, values.length);
  return row;
}
