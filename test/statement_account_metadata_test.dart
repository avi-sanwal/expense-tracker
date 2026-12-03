import 'dart:convert';
import 'dart:typed_data';

import 'package:excel_ce/excel_ce.dart';
import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/modules/ingestion/statement_importer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ParsedTable csvTable(String text) => StatementImporter.parseFileBytes(
        Uint8List.fromList(utf8.encode(text)), 'csv');
  const data = 'Date,Description,Debit\n2026-01-01,Shop,1\n';

  test('CSV metadata is reduced to four digits and resolves only a unique account', () {
    final table = csvTable('Statement account number,123456780042\n$data');
    expect(table.accountSuffix, '0042');
    expect(table.headers, ['Date', 'Description', 'Debit']);
    expect(table.rows, [['2026-01-01', 'Shop', '1']]);
    final a = Account(id: 'a', type: AccountType.bankSavings, currency: 'INR', suffix: '0042');
    final b = Account(id: 'b', type: AccountType.bankCurrent, currency: 'INR', suffix: '0042');
    expect(resolveAccountSuffix(table.accountSuffix, [a], []).accountId, 'a');
    expect(resolveAccountSuffix(table.accountSuffix, [a, b], []).status, AccountSuffixMatchStatus.ambiguous);
    expect(resolveAccountSuffix(table.accountSuffix, [a, b], []).accountId, isNull);
  });

  test('ending metadata accepts exactly four digits, preserving zeros', () {
    expect(csvTable('Statement account ending,0042\n$data').accountSuffix, '0042');
    expect(csvTable('Statement account ending,12345\n$data').accountSuffix, isNull);
  });

  test('a unique card suffix selects the card holder account', () {
    final table = csvTable('Statement account ending,0042\n$data');
    final account = Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR');
    final card = PaymentInstrument(id: 'card', accountId: 'bank', kind: PaymentInstrumentKind.debitCard, suffix: '0042');
    expect(resolveAccountSuffix(table.accountSuffix, [account], [card]).accountId, 'bank');
  });

  test('an account and another account card sharing a suffix stay ambiguous', () {
    final table = csvTable('Statement account ending,0042\n$data');
    final owner = Account(id: 'owner', type: AccountType.bankSavings, currency: 'INR');
    final other = Account(id: 'other', type: AccountType.bankCurrent, currency: 'INR', suffix: '0042');
    final card = PaymentInstrument(id: 'card', accountId: 'owner', kind: PaymentInstrumentKind.debitCard, suffix: '0042');
    final match = resolveAccountSuffix(table.accountSuffix, [owner, other], [card]);
    expect(match.status, AccountSuffixMatchStatus.ambiguous);
    expect(match.accountId, isNull);
  });

  test('duplicate, invalid and transaction-column values are not evidence', () {
    for (final prefix in [
      'Statement account number,12340042\nStatement account number,12340042\n',
      'Statement account ending,0042\nStatement account number,12340042\n',
      'Statement account number,xx0042\n',
      'Statement account number,12340042,extra\n',
    ]) {
      expect(csvTable('$prefix$data').accountSuffix, isNull);
    }
    final table = csvTable('Date,Description,Debit,Account Number\n2026-01-01,ref 0042,1,12340042\n');
    expect(table.accountSuffix, isNull);
  });

  test('XLSX text metadata preserves zeros; numeric metadata is unavailable', () {
    ParsedTable parse(CellValue value) {
      final workbook = Excel.createExcel();
      final sheet = workbook[workbook.getDefaultSheet()!];
      sheet.appendRow([TextCellValue('Statement account number'), value]);
      sheet.appendRow([TextCellValue('Date'), TextCellValue('Description'), TextCellValue('Debit')]);
      sheet.appendRow([TextCellValue('2026-01-01'), TextCellValue('Shop'), TextCellValue('1')]);
      return StatementImporter.parseFileBytes(Uint8List.fromList(workbook.encode()!), 'xlsx');
    }
    expect(parse(TextCellValue('12340042')).accountSuffix, '0042');
    expect(parse(IntCellValue(12340042)).accountSuffix, isNull);
  });
}
