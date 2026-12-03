import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

const _sampleDigest = '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc';
const _unlistedCategory = '11111111-1111-4111-8111-111111111111';

void main() {
  final categories = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
  );
  final categoryId = categories.categories.first.uuid;
  final verified = _mapping(categoryId);

  BundledMerchantCatalog load(List<Object?> registry, List<Object?> mappings) =>
      BundledMerchantCatalog.fromJsonStrings(
        registryJson: jsonEncode({'version': 1, 'merchants': registry}),
        verifiedMappingsJson: jsonEncode(mappings),
        categories: categories,
      );

  test('an exact alias returns the worker v1 digest and verified category', () {
    final catalog = load([_merchant('sample-shop', 'Sample-Shop')], [verified]);
    final match = catalog.matchAlias('  SAMPLE   shop  ')!;
    expect(match.merchantId, 'sample-shop');
    expect(match.digest, _sampleDigest);
    expect(match.mode, MerchantCategoryMode.single);
    expect(match.verifiedCategoryId, categoryId);
    expect(match.verifiedRevision, 7);
    expect(match.needsCategoryReview, isFalse);
    expect(catalog.matchAlias('Sample'), isNull);
    expect(catalog.matchAlias('Paid to Sample Shop'), isNull);
    expect(catalog.matchAlias('Unknown shop'), isNull);
  });

  test('multiple-category and unverified merchants remain recognized', () {
    final multi = load([_merchant('sample-shop', 'Sample Shop', 'multi')], [verified]);
    final result = multi.matchAlias('Sample Shop')!;
    expect(result.mode, MerchantCategoryMode.multi);
    expect(result.merchantId, 'sample-shop');
    expect(result.verifiedCategoryId, isNull);
    expect(result.verifiedRevision, isNull);
    expect(result.needsCategoryReview, isFalse);

    final unlisted = load([_merchant('sample-shop', 'Sample Shop')], [
      _mapping(_unlistedCategory),
    ]);
    expect(unlisted.matchAlias('Sample Shop')!.verifiedCategoryId, isNull);
    expect(unlisted.matchAlias('Sample Shop')!.needsCategoryReview, isTrue);
    final unmapped = load([_merchant('sample-shop', 'Sample Shop')], []);
    expect(unmapped.matchAlias('Sample Shop')!.verifiedCategoryId, isNull);
    expect(unmapped.matchAlias('Sample Shop')!.needsCategoryReview, isFalse);
  });

  test('matches shared worker alias normalization vectors', () {
    final vectors = jsonDecode(File(
      'services/merchant/test/fixtures/merchant_alias_normalization.json',
    ).readAsStringSync()) as List<dynamic>;
    for (final value in vectors) {
      final vector = value as Map<String, dynamic>;
      final input = vector['input'] as String;
      final key = vector['key'] as String;
      if (key.isEmpty) {
        expect(() => load([_merchant('sample-shop', input)], []), throwsFormatException);
      } else {
        final catalog = load([_merchant('sample-shop', input)], []);
        expect(catalog.matchAlias(key)!.merchantId, 'sample-shop', reason: input);
      }
    }
  });

  test('rejects conflicting aliases and inconsistent verified mappings', () {
    final merchant = _merchant('sample-shop', 'Sample Shop');
    expect(() => load([merchant, _merchant('second-shop', 'Sample-Shop')], []),
        throwsFormatException);
    for (final mappings in [
      [{...verified, 'digest': 'a' * 64}],
      [{...verified, 'scope': 'sample-shop:delivery'}],
      [{...verified, 'merchantId': 'second-shop', 'scope': 'second-shop'}],
      [verified, {...verified, 'categoryId': _unlistedCategory, 'revision': 8}],
      [{...verified, 'evidence': 'synthetic-private-evidence'}],
    ]) {
      expect(() => load([merchant], mappings), throwsFormatException);
    }
  });
}

Map<String, Object?> _merchant(String id, String name, [String mode = 'single']) => {
  'id': id,
  'categoryMode': mode,
  'aliases': [
    {'name': name, 'provenance': 'synthetic-public-source'},
  ],
};

Map<String, Object?> _mapping(String categoryId) => {
  'merchantId': 'sample-shop',
  'scope': 'sample-shop',
  'digest': _sampleDigest,
  'categoryId': categoryId,
  'revision': 7,
};
