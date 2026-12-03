import '../core/privacy/metadata.dart';

enum LedgerCategoryRuleOrigin { userWritten, userVerified }

final class LedgerCategoryRule {
  LedgerCategoryRule({required String key, required this.accountId,
    required this.categoryId, required this.origin}) : key = normalizeKey(key);

  final String key;
  final String? accountId;
  final String categoryId;
  final LedgerCategoryRuleOrigin origin;

  static String normalizeKey(String key) {
    final value = key.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (value.isEmpty || value.length > 256 || containsExternalNumberInCategoryText(value)) {
      throw ArgumentError('Invalid category rule key.');
    }
    return value;
  }
}
