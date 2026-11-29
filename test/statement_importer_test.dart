import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/modules/ingestion/statement_importer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
