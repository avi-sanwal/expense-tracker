import 'dart:convert';
import 'dart:typed_data';

import 'package:excel_ce/excel_ce.dart';
import 'package:expense_log_app/modules/ingestion/statement_importer.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preview carries evidence without changing its legacy item', () async {
    await HeuristicCategoriser.loadFromAsset();
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          final args = call.arguments as Map<Object?, Object?>?;
          if (args?['sql'] == 'PRAGMA user_version') return [{'user_version': 0}];
          return <Map<String, Object?>>[];
        case 'execute':
          return null;
        case 'update':
          final updateArgs = call.arguments as Map<Object?, Object?>?;
          if ((updateArgs?['sql'] as String? ?? '').startsWith('UPDATE ledger_categories')) return 0;
          throw StateError('Unexpected database update');
        case 'insert':
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    const table = ParsedTable(headers: ['Date', 'Description', 'Debit', 'Credit'], rows: [
      ['2024-02-29', 'Shop ref 1234', '1.20', ''],
    ]);
    const template = BankTemplate(bankName: 'Sample', dateCol: 'Date',
        descCol: 'Description', debitCol: 'Debit', creditCol: 'Credit');
    final unknown = await StatementImporter.buildPreview(table: table, template: template, sourceType: 'csv');
    final inr = await StatementImporter.buildPreview(table: table, template: template,
        sourceType: 'csv', evidenceCurrency: 'INR');
    expect(unknown.rows.single.evidence!.amountMinorUnits, isNull);
    expect(inr.rows.single.evidence!.amountMinorUnits, -120);
    expect(inr.rows.single.item.amount, 1.2);
    expect(inr.rows.single.item.merchant, 'Shop ref 1234');
  });

  test('CSV debit and credit preserve exact signed paise', () {
    final table = StatementImporter.parseFileBytes(Uint8List.fromList(utf8.encode(
      'Date,Description,Debit,Credit\n2024-02-29,Shop ref 1234,001.20,\n'
      '2024-02-29,Refund,,2.50\n',
    )), 'csv');
    final debit = StatementEvidence.fromMappedFields(
      date: table.rows[0][0], debit: table.rows[0][2], credit: table.rows[0][3],
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    final credit = StatementEvidence.fromMappedFields(
      date: table.rows[1][0], debit: table.rows[1][2], credit: table.rows[1][3],
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    expect(debit.amountMinorUnits, -120);
    expect(debit.direction, StatementDirection.debit);
    expect(credit.amountMinorUnits, 250);
    expect(credit.direction, StatementDirection.credit);
    expect(debit.sourceDate, DateTime.utc(2024, 2, 29));
    expect(debit.sourceDatePrecision, LedgerEntryDatePrecision.calendarDate);
  });

  test('accepts valid Indian and international grouping only', () {
    StatementEvidence evidence(String amount) => StatementEvidence.fromMappedFields(
      date: '2024-02-29', debit: amount, credit: '',
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    for (final amount in ['1234567.89', '12,34,567.89', '1,234,567.89']) {
      expect(evidence(amount).amountMinorUnits, -123456789);
    }
    for (final amount in ['1,23,4.00', '1234,567.89', '1,,234.00', '1,234.5,0']) {
      expect(evidence(amount).amountMinorUnits, isNull);
    }
  });

  test('unknown currency and ambiguous or malformed amounts remain unconfirmed', () {
    StatementEvidence evidence(String debit, String? credit, {String? currency = 'INR', bool explicit = true}) =>
        StatementEvidence.fromMappedFields(date: '2024-02-29', debit: debit, credit: credit,
          hasDistinctCreditColumn: credit != null, debitColumnIsExplicit: explicit, currency: currency);
    for (final value in [
      evidence('1', '', currency: null), evidence('1', '2'),
      evidence('-1', ''), evidence('1.001', ''), evidence('1x', ''),
      evidence('92233720368547758.08', ''),
      evidence('1', null, explicit: false), evidence('1', 'invalid'),
    ]) {
      expect(value.amountMinorUnits, isNull);
      expect(value.direction, isNull);
    }
  });

  test('offset timestamp retains source day and instant', () {
    final evidence = StatementEvidence.fromMappedFields(
      date: '2024-02-29T00:30:00.125+05:30', debit: '1', credit: '',
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    expect(evidence.sourceDate, DateTime.utc(2024, 2, 29));
    expect(evidence.eventInstant, DateTime.utc(2024, 2, 28, 19, 0, 0, 125));
    expect(evidence.sourceDatePrecision, LedgerEntryDatePrecision.instant);
  });

  test('timestamp without an offset is not represented as a known instant', () {
    final evidence = StatementEvidence.fromMappedFields(
      date: '2024-02-29T12:30:00', debit: '1', credit: '',
      hasDistinctCreditColumn: true, debitColumnIsExplicit: true, currency: 'INR',
    );
    expect(evidence.sourceDate, isNull);
    expect(evidence.eventInstant, isNull);
    expect(evidence.sourceDatePrecision, isNull);
  });

  test('invalid time and offset do not become date evidence', () {
    for (final date in ['2024-02-29T25:00:00Z', '2024-02-29T12:00:00+05:99']) {
      final evidence = StatementEvidence.fromMappedFields(
        date: date, debit: '1', credit: '', hasDistinctCreditColumn: true,
        debitColumnIsExplicit: true, currency: 'INR',
      );
      expect(evidence.sourceDate, isNull);
    }
  });

  test('Excel numeric amount can yield exact paise for a mapped debit', () {
    final workbook = Excel.createExcel();
    final sheet = workbook[workbook.getDefaultSheet()!];
    sheet.appendRow([TextCellValue('Date'), TextCellValue('Debit')]);
    sheet.appendRow([TextCellValue('2024-02-29'), DoubleCellValue(125.5)]);
    final table = StatementImporter.parseFileBytes(Uint8List.fromList(workbook.encode()!), 'xlsx');
    final evidence = StatementEvidence.fromMappedFields(
      date: table.rows.single[0], debit: table.rows.single[1], credit: null,
      hasDistinctCreditColumn: false, debitColumnIsExplicit: true, currency: 'INR',
    );
    expect(evidence.amountMinorUnits, -12550);
  });
}
