final _externalNumberPattern = RegExp(
  r'\p{Nd}(?:[\p{Z}\s.\-/]*\p{Nd}){4}',
  unicode: true,
);
final _categoryExternalNumberPattern = RegExp(
  r'\p{Nd}{5}|\p{Nd}(?:[\p{Z}\s.\-/]*\p{Nd}){8}',
  unicode: true,
);
const _descriptorSeparator = r'[\p{Z}\s.:#()/\-]+';
final _labeledExternalNumberPattern = RegExp(
  r'(?:^|[^\p{L}\p{M}\p{N}_])(?:account|acct|card|a/c)'
  '(?:$_descriptorSeparator(?:number|no))?'
  '$_descriptorSeparator${_externalNumberPattern.pattern}',
  caseSensitive: false,
  unicode: true,
);

/// Identifies five or more decimal digits, including grouped Unicode digits.
bool containsExternalNumber(String value) => _externalNumberPattern.hasMatch(value);

/// Identifies long digit runs and explicitly labeled account and card numbers.
bool containsExternalNumberInCategoryText(String value) =>
    _categoryExternalNumberPattern.hasMatch(value) ||
    _labeledExternalNumberPattern.hasMatch(value);
