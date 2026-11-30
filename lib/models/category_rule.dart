abstract final class CategoryRule {
  static const modelKeywordPattern = r'^[a-z]+(?: [a-z]+){0,5}$';
  static final _modelPhrase = RegExp(modelKeywordPattern);
  static final _spaces = RegExp(r' +');
  static final _separator = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

  static String normalizeModelKeyword(String keyword) {
    final normalized = keyword.toLowerCase().replaceAll(_spaces, ' ').trim();
    if (!isCanonicalModelKeyword(normalized)) {
      throw const FormatException(
        'Use a phrase of 3 to 64 letters and spaces, up to six words.',
      );
    }
    return normalized;
  }

  static bool isCanonicalModelKeyword(String keyword) =>
      keyword.length >= 3 &&
      keyword.length <= 64 &&
      _modelPhrase.hasMatch(keyword);

  static String normalizeMerchantText(String merchant) =>
      merchant.toLowerCase().replaceAll(_separator, ' ').trim();
}
