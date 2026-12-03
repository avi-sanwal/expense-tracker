final _externalNumberPattern = RegExp(
  r'\p{Nd}(?:[\p{Z}\s.\-/]*\p{Nd}){4}',
  unicode: true,
);

/// Identifies five or more decimal digits, including grouped Unicode digits.
bool containsExternalNumber(String value) => _externalNumberPattern.hasMatch(value);
