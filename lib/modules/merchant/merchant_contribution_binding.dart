import 'dart:convert';

import 'package:crypto/crypto.dart';

/// A wire-format binding. Callers must separately establish that the digest
/// belongs to the public registry and the category is a permitted built-in.
final class MerchantContributionBinding {
  MerchantContributionBinding({
    required this.requestId,
    required this.merchantDigest,
    required this.categoryId,
  }) {
    if (!_matches(_uuid, requestId) ||
        !_matches(_digest, merchantDigest) ||
        !_matches(_uuid, categoryId)) {
      throw const FormatException('Invalid contribution fields');
    }
  }

  static final _uuid = RegExp(r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}');
  static final _digest = RegExp(r'[0-9a-f]{64}');
  static final _token = RegExp(r'[\x21-\x7e]+');

  static bool _matches(RegExp pattern, String value) {
    final match = pattern.matchAsPrefix(value);
    return match != null && match.end == value.length;
  }

  final String requestId;
  final String merchantDigest;
  final String categoryId;

  String get requestHash => sha256.convert(utf8.encode(
        'expense-log:merchant-correction:v1\n$requestId\n$merchantDigest\n$categoryId',
      )).toString();

  Map<String, Object> toEnvelope(String integrityToken) {
    if (integrityToken.isEmpty || integrityToken.length > 16384 ||
        !_matches(_token, integrityToken)) {
      throw const FormatException('Invalid integrity token');
    }
    return {
      'action': 'merchant-correction',
      'schemaVersion': 1,
      'requestId': requestId,
      'merchantDigest': merchantDigest,
      'categoryId': categoryId,
      'integrityToken': integrityToken,
    };
  }
}
