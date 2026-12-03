final _externalNumberPattern = RegExp(
  r'\p{Nd}(?:[\p{Z}\s.\-/]*\p{Nd}){4,}',
  unicode: true,
);
final _adjacentYearRangePattern = RegExp(
  r'^([0-9]{4})[\p{Z}\s]*[-/][\p{Z}\s]*([0-9]{2}|[0-9]{4})$',
  unicode: true,
);

/// Identifies five or more decimal digits, including grouped Unicode digits.
bool containsExternalNumber(String value) => _externalNumberPattern.hasMatch(value);

/// Identifies grouped external numbers while allowing adjacent-year labels.
bool containsExternalNumberInCategoryText(String value) {
  for (final run in _externalNumberPattern.allMatches(value)) {
    final yearRange = _adjacentYearRangePattern.firstMatch(run.group(0)!);
    if (yearRange == null) return true;
    final nextYear = int.parse(yearRange.group(1)!) + 1;
    final endYear = yearRange.group(2)!;
    if (int.parse(endYear) != (endYear.length == 2 ? nextYear % 100 : nextYear)) {
      return true;
    }
  }
  return false;
}
