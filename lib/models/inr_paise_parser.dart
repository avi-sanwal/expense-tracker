final _minimumPaise = BigInt.parse('-9223372036854775808');
final _maximumPaise = BigInt.parse('9223372036854775807');
final _rupeeAmountPattern = RegExp(r'^([+-]?)([0-9]*)(?:\.([0-9]*))?$');

/// Parses a decimal rupee amount into signed integer paise.
///
/// Extra fractional digits are accepted only when they are zero, so values
/// with fractional paise are rejected without rounding.
int? parseRupeesToPaise(String input) {
  if (input.length > 256) return null;
  final value = input.trim();
  final match = _rupeeAmountPattern.firstMatch(value);
  if (match == null) return null;

  final wholeDigits = match.group(2)!;
  final fractionDigits = match.group(3) ?? '';
  if (wholeDigits.isEmpty && fractionDigits.isEmpty) return null;
  if (fractionDigits.length > 2 &&
      fractionDigits.substring(2).contains(RegExp(r'[^0]'))) {
    return null;
  }

  final paiseDigits = fractionDigits.padRight(2, '0').substring(0, 2);
  final absolutePaise = BigInt.tryParse(
    '${wholeDigits.isEmpty ? '0' : wholeDigits}$paiseDigits',
  );
  if (absolutePaise == null) return null;

  final signedPaise = match.group(1) == '-' ? -absolutePaise : absolutePaise;
  if (signedPaise < _minimumPaise || signedPaise > _maximumPaise) return null;
  return signedPaise.toInt();
}
