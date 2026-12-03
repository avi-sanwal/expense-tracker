import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/ui/screens/import_screen.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/ingestion/ledger_intake.dart';
import 'package:expense_log_app/modules/ingestion/statement_importer.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final class _SampleFile extends PlatformFile {
  _SampleFile(this.contents);

  final String contents;

  @override
  String get name => 'statement.csv';
  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(utf8.encode(contents));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SamplePicker extends FilePickerPlatform {
  _SamplePicker({this.contents = 'Date,Description,Debit (INR)\n'
      '2026-01-01,Sample One,10\n'
      '2026-01-02,Sample Two,20\n'});

  final String contents;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle, String? initialDirectory, FileType type = FileType.any,
    List<String>? allowedExtensions, Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0, AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(), WebOptions webOptions = const WebOptions(),
  }) async => _SampleFile(contents);
}

Map<String, Object?> _insertRow(String sql, List values) {
  final match = RegExp(r'\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)').firstMatch(sql)!;
  final columns = match.group(1)!.split(',').map((column) => column.trim());
  var index = 0;
  final row = Map<String, Object?>.fromIterables(columns, match.group(2)!.split(',').map((token) {
    switch (token.trim().toUpperCase()) {
      case '?': return values[index++];
      case 'NULL': return null;
      default: throw StateError('Unexpected insert value expression.');
    }
  }));
  expect(index, values.length);
  return row;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('unknown currency or direction stays available for review', () {
    const table = ParsedTable(headers: ['Date', 'Description', 'Amount'], rows: [
      ['2026-01-01', 'Sample reference 123456', '10'],
    ]);
    const template = BankTemplate(bankName: 'Sample', dateCol: 'Date',
        descCol: 'Description', debitCol: 'Amount');
    final unknown = StatementImporter.buildLedgerPreview(table: table, template: template);
    final inr = StatementImporter.buildLedgerPreview(table: table, template: template, evidenceCurrency: 'INR');
    expect(unknown.rows.single.amountMinorUnits, isNull);
    expect(inr.rows.single.amountMinorUnits, isNull);
    expect(inr.rows.single.sourceDate, DateTime.utc(2026, 1, 1));
  });
  test('only a structured unambiguous IMPS RRN becomes reference evidence', () {
    const template = BankTemplate(bankName: 'Sample', dateCol: 'Date',
        descCol: 'Description', debitCol: 'Debit (INR)');
    LedgerStatementPreview parse(List<String> headers, List<String> row) =>
        StatementImporter.buildLedgerPreview(table: ParsedTable(headers: headers, rows: [row]),
            template: template, evidenceCurrency: 'INR');
    final headers = ['Date', 'Description', 'Debit (INR)', 'Product Type', 'RRN'];
    final valid = parse(headers, ['2026-01-01', 'Shop', '1', ' imps ', '000000001234']).rows.single;
    expect(valid.impsRrn, '000000001234');
    final entry = statementLedgerEntry(id: 'entry', evidence: valid).entry;
    expect(entry.observation.provenance.sourceReference, '000000001234');
    expect(entry.observation.provenance.sourceReferenceKind, LedgerReferenceKind.impsRrn);
    for (final row in [
      ['2026-01-01', 'IMPS ref 000000001234', '1', '', ''],
      ['2026-01-01', 'Shop', '1', 'UPI', '000000001234'],
      ['2026-01-01', 'Shop', '1', 'IMPS', '1234'],
      ['2026-01-01', 'Shop', '1', 'IMPS', '１２３４５６７８９０１２'],
    ]) {
      expect(parse(headers, row).rows.single.impsRrn, isNull);
    }
    expect(parse([...headers, 'RRN'], ['2026-01-01', 'Shop', '1', 'IMPS',
        '000000001234', '000000005678']).rows.single.impsRrn, isNull);
  });
  test('statement labels with private markers or excessive length are withheld', () {
    const template = BankTemplate(bankName: 'Sample', dateCol: 'Date',
        descCol: 'Description', debitCol: 'Debit (INR)');
    final descriptions = ['7-Eleven Café', 'Account 1234', 'Shop １２３４５６',
      'name@bank', 'a' * 161];
    final result = StatementImporter.buildLedgerPreview(table: ParsedTable(
      headers: const ['Date', 'Description', 'Debit (INR)'],
      rows: [for (final label in descriptions) ['2026-01-01', label, '1']],
    ), template: template, evidenceCurrency: 'INR');
    expect(result.merchantLabels, ['7-Eleven Café', null, null, null, null]);
  });
  testWidgets('statement commit rolls back and retry keeps preview IDs', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    FilePickerPlatform.instance = _SamplePicker();
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final rows = <Map<String, Object?>>[];
    final attemptedIds = <String>[];
    var before = 0;
    var count = 0;
    var fail = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          expect(sql.contains('FROM transactions'), isFalse);
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) { before = rows.length; return {'transactionId': 1}; }
          if (sql == 'ROLLBACK') rows.removeRange(before, rows.length);
          return null;
        case 'insert':
          expect(sql, contains('INTO ledger_entries'));
          final row = _insertRow(sql, args?['arguments'] as List? ?? []);
          attemptedIds.add(row['id']! as String);
          count++;
          if (fail && count == 2) throw PlatformException(code: 'sqlite_error');
          rows.add(row);
          return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = oldPicker;
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ImportScreen(onImported: () {}))));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    expect(rows, isEmpty);
    final button = find.text('Import 2 transactions');
    await tester.scrollUntilVisible(button, 150);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(rows, isEmpty);
    await tester.scrollUntilVisible(find.text('Choose CSV or Excel File'), -150);
    await tester.pumpAndSettle();
    expect(find.text('Import failed. No transactions were saved.'), findsOneWidget);
    final initialIds = List<String>.from(attemptedIds);
    fail = false;
    await tester.scrollUntilVisible(button, 150);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(rows, hasLength(2));
    expect(attemptedIds.skip(2), initialIds);
    expect(rows.map((row) => row['needs_review']), everyElement(1));
    expect(rows.map((row) => row['minor_units']), [-1000, -2000]);
  });

  testWidgets('Unassigned import links repeated rows to the first row only', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    FilePickerPlatform.instance = _SamplePicker(contents:
      'Date,Description,Debit (INR)\n'
      '2026-01-01,Sample Repeat,24.51\n'
      '2026-01-01,Sample Repeat,24.51\n'
      '2026-01-01,Sample Repeat,24.51\n',
    );
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final rows = <Map<String, Object?>>[];
    final links = <Map<String, Object?>>[];
    final historicalReads = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = args?['arguments'] as List? ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) {
            if (sql.contains('WHERE id IN (') || sql.contains('WHERE id = ?')) {
              return rows.where((row) => values.contains(row['id'])).toList();
            }
            historicalReads.add(sql);
          }
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'insert':
          final row = _insertRow(sql, values);
          if (sql.contains('INTO ledger_entries')) {
            rows.add(row);
          } else if (sql.contains('INTO ledger_duplicate_reviews')) {
            links.add(row);
          } else {
            throw StateError('Unexpected database insert.');
          }
          return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = oldPicker;
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    var imported = false;
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: ImportScreen(onImported: () => imported = true),
    )));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final preview = find.text('3 entries to review');
    await tester.scrollUntilVisible(preview, 150);
    await tester.ensureVisible(preview);
    await tester.pumpAndSettle();
    expect(find.text('2 possible duplicate entries require Review.'), findsOneWidget);
    await tester.tap(preview.hitTestable());
    await tester.pumpAndSettle();
    final previewRows = tester.widgetList<ListTile>(
      find.widgetWithText(ListTile, 'Sample Repeat'),
    );
    expect(previewRows.map((tile) =>
        (tile.subtitle as Text).data!.contains('Possible duplicate')), [false, true, true]);
    await tester.tap(find.byTooltip('Close').hitTestable());
    await tester.pumpAndSettle();
    expect(rows, isEmpty);

    final button = find.text('Import 3 transactions');
    await tester.scrollUntilVisible(button, 150);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button.hitTestable());
    await tester.pumpAndSettle();
    expect(imported, isTrue);
    expect(historicalReads, isEmpty);
    expect(rows.map((row) => row['selected_account_id']), everyElement(isNull));
    expect(rows.map((row) => row['possible_duplicate']), [0, 1, 1]);
    expect(rows.skip(1).map((row) => row['needs_review']), everyElement(1));
    expect(links.map((row) => (row['candidate_entry_id'], row['original_entry_id'])), [
      (rows[1]['id'], rows.first['id']),
      (rows[2]['id'], rows.first['id']),
    ]);
  });

  testWidgets('new matching ledger observation refreshes the preview without inserts', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    FilePickerPlatform.instance = _SamplePicker();
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var matchingEntryArrived = false;
    var inserts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return [{
            'id': 'bank', 'type': 'bankSavings', 'currency': 'INR',
            'institution': 'Sample Bank', 'alias': null, 'suffix': null,
          }];
          if (sql.contains('FROM ledger_entries') && matchingEntryArrived) return [{
            'id': 'prior', 'minor_units': -1000, 'currency_code': 'INR',
            'currency_precision': 2, 'source_date': '2026-01-01',
            'source_date_precision': 'calendarDate', 'source_civil_date': null,
            'source': 'notification', 'source_reference': null,
            'captured_at': null, 'merchant_label': 'Existing', 'needs_review': 0,
            'possible_duplicate': 0, 'selected_account_id': 'bank',
            'selected_treatment': 'expense', 'selected_category_id': null,
          }];
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'insert': inserts++; return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = oldPicker;
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ImportScreen(onImported: () {}))));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();

    final screen = find.byType(ImportScreen);
    final importScrollable = find.descendant(
      of: screen, matching: find.byType(Scrollable),
    ).first;
    Future<void> scrollTo(Finder target, double delta) async {
      await tester.scrollUntilVisible(target, delta, scrollable: importScrollable);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }

    final account = find.text('Unassigned');
    await scrollTo(account, 150);
    await tester.tap(account.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sample Bank · bankSavings').last.hitTestable());
    await tester.pumpAndSettle();
    matchingEntryArrived = true;
    final button = find.text('Import 2 transactions');
    await scrollTo(button, 150);
    await tester.tap(button.hitTestable());
    await tester.pumpAndSettle();
    expect(inserts, 0);
    expect(find.textContaining('Review the refreshed preview'), findsOneWidget);
    final duplicateSummary = find.descendant(
      of: screen, matching: find.textContaining('possible duplicate entries require Review.'),
    );
    await scrollTo(duplicateSummary, -150);
    expect(duplicateSummary, findsOneWidget);
  });
}
