import '../modules/reports/ledger_spending_report.dart';

String formatLedgerMinorUnits(BigInt amount, LedgerReportCurrency currency) {
  final precision = currency.currencyPrecision;
  final digits = amount.abs().toString().padLeft(precision + 1, '0');
  final decimal = digits.length - precision;
  final whole = digits.substring(0, decimal);
  final fraction = digits.substring(decimal).replaceFirst(RegExp(r'0+$'), '');
  final isInr = currency.currencyCode == 'INR';
  final prefix = isInr ? '\u20b9' : '${currency.currencyCode} ';
  final integral = isInr ? _groupRupees(whole) : whole;
  final sign = amount.isNegative ? '-' : '';
  return '$sign$prefix$integral${fraction.isEmpty ? '' : '.$fraction'}';
}

String _groupRupees(String digits) {
  if (digits.length <= 3) return digits;
  final groups = [digits.substring(digits.length - 3)];
  var end = digits.length - 3;
  while (end > 0) {
    final start = end > 2 ? end - 2 : 0;
    groups.add(digits.substring(start, end));
    end = start;
  }
  return groups.reversed.join(',');
}
