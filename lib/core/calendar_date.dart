final _isoDatePrefix = RegExp(r'^([+-]?\d{4,6})-?(\d{2})-?(\d{2})');

bool hasValidIsoCalendarDate(String value) {
  final parts = _isoDatePrefix.firstMatch(value);
  return parts != null && isValidCalendarDate(
    int.parse(parts.group(1)!),
    int.parse(parts.group(2)!),
    int.parse(parts.group(3)!),
  );
}

bool isValidCalendarDate(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  try {
    final date = DateTime.utc(year, month, day);
    return date.year == year && date.month == month && date.day == day;
  } on ArgumentError {
    return false;
  }
}
