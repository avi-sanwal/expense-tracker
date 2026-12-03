import 'package:unorm_dart/unorm_dart.dart' as unorm;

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
    final value = unorm.nfc(key.toLowerCase()).trim().replaceAll(RegExp(r'\s+'), ' ');
    final validationValue = value.replaceAll(RegExp(r'[^\p{L}\p{Nd}/]+', unicode: true), ' ');
    if (value.isEmpty || value.length > 256 ||
        containsExternalNumberInCategoryText(validationValue)) {
      throw ArgumentError('Invalid category rule key.');
    }
    return value;
  }
}
