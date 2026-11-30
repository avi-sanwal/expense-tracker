import 'dart:convert';
import 'dart:typed_data';

import 'package:excel_ce/excel_ce.dart';
import 'package:expense_log_app/modules/ingestion/statement_importer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads a compressed XLSX statement with text and numeric cells', () {
    final workbook = Excel.createExcel();
    final sheet = workbook[workbook.getDefaultSheet()!];
    sheet.appendRow([
      TextCellValue('Date'),
      TextCellValue('Description'),
      TextCellValue('Amount'),
    ]);
    sheet.appendRow([
      TextCellValue('2026-01-01'),
      TextCellValue('Sample shop'),
      DoubleCellValue(125.50),
    ]);

    final table = StatementImporter.parseFileBytes(
      Uint8List.fromList(workbook.encode()!),
      'xlsx',
    );

    expect(table.headers, ['Date', 'Description', 'Amount']);
    expect(table.rows, [['2026-01-01', 'Sample shop', '125.5']]);
  });

  test('parses quoted CSV fields and preserves leading zeros', () {
    final bytes = Uint8List.fromList(
      utf8.encode('Date,Description,Amount\r\n2026-01-01,"Shop, cafe",001.20\r\n'),
    );

    final table = StatementImporter.parseFileBytes(bytes, 'csv');

    expect(table.headers, ['Date', 'Description', 'Amount']);
    expect(table.rows, [
      ['2026-01-01', 'Shop, cafe', '001.20'],
    ]);
  });

  test('rejects impossible dates in ISO and day-first formats', () {
    for (final date in ['2026-02-31', '2026-02-31T12:00:00+05:30', '31/02/2026', '29/02/2025']) {
      expect(() => StatementImporter.parseStrictDate(date), throwsFormatException);
    }
  });

  test('accepts a leap day in ISO and day-first formats', () {
    expect(StatementImporter.parseStrictDate('2024-02-29'), DateTime(2024, 2, 29));
    expect(StatementImporter.parseStrictDate('29/02/2024'), DateTime(2024, 2, 29));
  });

  test('preserves ISO timezone conversion across calendar days', () {
    expect(
      StatementImporter.parseStrictDate('2024-02-29T00:30:00+05:30'),
      DateTime.utc(2024, 2, 28, 19),
    );
  });
}
