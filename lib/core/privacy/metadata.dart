const _numberSeparator = r'[\p{Z}\s./\p{Pd}\u2212\u00B7\u2022]*';
final _decimalDigit = RegExp(r'\p{Nd}', unicode: true);
final _externalNumberPattern = RegExp(
  r'\p{Nd}(?:' '$_numberSeparator' r'\p{Nd}){4}',
  unicode: true,
);
final _categoryExternalNumberPattern = RegExp(
  r'\p{Nd}{5}|\p{Nd}(?:' '$_numberSeparator' r'\p{Nd}){8}',
  unicode: true,
);
const _descriptorSeparator = r'[\p{Z}\s.:#()/\-]+';
final _labeledExternalNumberPattern = RegExp(
  r'(?:^|[^\p{L}\p{M}\p{N}_])(?:account|acct|card|a/c)'
  '(?:$_descriptorSeparator'
  r'(?:number|no|ending[\p{Z}\s]+(?:in|with)))?'
  '$_descriptorSeparator${_externalNumberPattern.pattern}',
  caseSensitive: false,
  unicode: true,
);

/// Identifies five or more decimal digits, including grouped Unicode digits.
bool containsExternalNumber(String value) => _externalNumberPattern.hasMatch(value);

/// Account labels may retain at most four external digits in total.
bool containsTooManyAccountDigits(String value) =>
    _decimalDigit.allMatches(value).take(5).length > 4;

/// Identifies long digit runs and explicitly labeled account and card numbers.
bool containsExternalNumberInCategoryText(String value) =>
    _categoryExternalNumberPattern.hasMatch(value) ||
    _labeledExternalNumberPattern.hasMatch(value);
