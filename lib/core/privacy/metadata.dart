final _externalNumberPattern = RegExp(
  r'\p{Nd}(?:[\p{Z}\s.\-/]*\p{Nd}){4}',
  unicode: true,
);
final _categoryExternalNumberPattern = RegExp(
  r'\p{Nd}{5}|\p{Nd}(?:[\p{Z}\s.\-/]*\p{Nd}){8}',
  unicode: true,
);

/// Identifies five or more decimal digits, including grouped Unicode digits.
bool containsExternalNumber(String value) => _externalNumberPattern.hasMatch(value);

/// Identifies five contiguous or nine grouped digits in private category text.
bool containsExternalNumberInCategoryText(String value) =>
    _categoryExternalNumberPattern.hasMatch(value);
