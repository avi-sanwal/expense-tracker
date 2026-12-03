final _minimumMinorUnits = BigInt.parse('-9223372036854775808');
final _maximumMinorUnits = BigInt.parse('9223372036854775807');
final _decimalAmountPattern = RegExp(r'^([+-]?)([0-9]*)(?:\.([0-9]*))?$');

/// Parses a decimal rupee amount into signed integer paise.
int? parseRupeesToPaise(String input) =>
    parseDecimalToMinorUnits(input, currencyPrecision: 2);

/// Parses a decimal amount into signed integer minor units at precision 0 to 4.
///
/// Extra fractional digits are accepted only when they are zero.
int? parseDecimalToMinorUnits(
  String input, {
  required int currencyPrecision,
}) {
  if (input.length > 256 || currencyPrecision < 0 || currencyPrecision > 4) {
    return null;
  }
  final value = input.trim();
  final match = _decimalAmountPattern.firstMatch(value);
  if (match == null) return null;

  final wholeDigits = match.group(2)!;
  final fractionDigits = match.group(3) ?? '';
  if (wholeDigits.isEmpty && fractionDigits.isEmpty) return null;
  if (fractionDigits.length > currencyPrecision &&
      fractionDigits.substring(currencyPrecision).contains(RegExp(r'[^0]'))) {
    return null;
  }

  final minorFraction = fractionDigits
      .padRight(currencyPrecision, '0')
      .substring(0, currencyPrecision);
  final absoluteUnits = BigInt.tryParse(
    '${wholeDigits.isEmpty ? '0' : wholeDigits}$minorFraction',
  );
  if (absoluteUnits == null) return null;

  final signedUnits = match.group(1) == '-' ? -absoluteUnits : absoluteUnits;
  if (signedUnits < _minimumMinorUnits || signedUnits > _maximumMinorUnits) {
    return null;
  }
  return signedUnits.toInt();
}
