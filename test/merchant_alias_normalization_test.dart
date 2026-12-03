import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/models/category_rule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('merchant alias vectors match the app normalization', () {
    final vectors = jsonDecode(
      File('services/merchant/test/fixtures/merchant_alias_normalization.json').readAsStringSync(),
    ) as List<dynamic>;
    for (final value in vectors) {
      final vector = value as Map<String, dynamic>;
      expect(CategoryRule.normalizeMerchantText(vector['input'] as String), vector['key']);
    }
  });
}
