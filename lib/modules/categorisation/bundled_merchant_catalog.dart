import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/category_rule.dart';
import '../categories/built_in_category_catalog.dart';

enum MerchantCategoryMode { single, multi }

final class BundledMerchantMatch {
  const BundledMerchantMatch._({
    required this.merchantId,
    required this.digest,
    required this.mode,
    this.verifiedCategoryId,
    this.verifiedRevision,
    this.needsCategoryReview = false,
  });

  final String merchantId;
  final String digest;
  final MerchantCategoryMode mode;
  final String? verifiedCategoryId;
  final int? verifiedRevision;
  final bool needsCategoryReview;
}

final class BundledMerchantCatalog {
  BundledMerchantCatalog._(Map<String, BundledMerchantMatch> aliases, this.hasUnknownCategories)
      : _aliases = Map.unmodifiable(aliases);

  static final _merchantId = RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$');
  static final _aliasEvidence = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _categoryUuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static const _maxRegistryEntries = 10000;
  static const _maxWireRevision = 9007199254740991;

  final Map<String, BundledMerchantMatch> _aliases;
  final bool hasUnknownCategories;

  /// Joins the curated registry and the verified-only release export.
  factory BundledMerchantCatalog.fromJsonStrings({
    required String registryJson,
    required String verifiedMappingsJson,
    required BuiltInCategoryCatalog categories,
  }) {
    final registry = _record(
      _decode(registryJson), const {'version', 'merchants'},
    );
    final version = registry['version'];
    final merchants = registry['merchants'];
    if (version is! int || version != 1 || merchants is! List ||
        merchants.length > _maxRegistryEntries) {
      throw _invalidBundle;
    }

    final registryById = <String, ({String digest, MerchantCategoryMode mode})>{};
    final idsByAlias = <String, String>{};
    for (final merchant in merchants) {
      final entry = _record(merchant, const {'id', 'categoryMode', 'aliases'});
      final id = _text(entry['id'], 128);
      final mode = switch (entry['categoryMode']) {
        'single' => MerchantCategoryMode.single,
        'multi' => MerchantCategoryMode.multi,
        _ => throw _invalidBundle,
      };
      final aliases = entry['aliases'];
      if (!_merchantId.hasMatch(id) || registryById.containsKey(id) ||
          aliases is! List || aliases.isEmpty || aliases.length > 100) {
        throw _invalidBundle;
      }
      final digest = sha256.convert(utf8.encode('expense-log:merchant:v1:$id'));
      registryById[id] = (digest: digest.toString(), mode: mode);
      for (final alias in aliases) {
        final record = _record(alias, const {'name', 'provenance'});
        final key = CategoryRule.normalizeMerchantText(_text(record['name'], 200));
        _text(record['provenance'], 512);
        if (!_aliasEvidence.hasMatch(key) || idsByAlias.containsKey(key) ||
            idsByAlias.length >= _maxRegistryEntries) {
          throw _invalidBundle;
        }
        idsByAlias[key] = id;
      }
    }

    final mappings = _decode(verifiedMappingsJson);
    if (mappings is! List || mappings.length > registryById.length) {
      throw _invalidBundle;
    }
    final publicCategories = {
      for (final category in categories.categories)
        category.uuid.toLowerCase(): category.uuid,
    };
    final seenMappings = <String>{};
    final candidates = <String, ({String categoryId, int revision})>{};
    final unknownCategories = <String>{};
    var hasUnknownCategories = false;
    for (final mapping in mappings) {
      final row = _record(mapping, const {
        'merchantId', 'digest', 'scope', 'categoryId', 'revision',
      });
      final id = _text(row['merchantId'], 128);
      final merchant = registryById[id];
      final category = _text(row['categoryId'], 36);
      final revision = row['revision'];
      if (merchant == null || row['digest'] != merchant.digest ||
          row['scope'] != id || !seenMappings.add(id) ||
          !_categoryUuid.hasMatch(category) || revision is! int ||
          revision <= 0 || revision > _maxWireRevision) {
        throw _invalidBundle;
      }
      final installedCategory = publicCategories[category];
      if (installedCategory == null) hasUnknownCategories = true;
      if (merchant.mode == MerchantCategoryMode.single) {
        if (installedCategory == null) {
          unknownCategories.add(id);
        } else {
          candidates[id] = (categoryId: installedCategory, revision: revision);
        }
      }
    }
    final matches = {
      for (final entry in registryById.entries)
        entry.key: BundledMerchantMatch._(
          merchantId: entry.key,
          digest: entry.value.digest,
          mode: entry.value.mode,
          verifiedCategoryId: candidates[entry.key]?.categoryId,
          verifiedRevision: candidates[entry.key]?.revision,
          needsCategoryReview: unknownCategories.contains(entry.key),
        ),
    };
    return BundledMerchantCatalog._({
      for (final entry in idsByAlias.entries) entry.key: matches[entry.value]!,
    }, hasUnknownCategories);
  }

  BundledMerchantMatch? matchAlias(String merchantLabel) =>
      _aliases[CategoryRule.normalizeMerchantText(merchantLabel)];
}

const _invalidBundle = FormatException('Invalid bundled merchant catalog.');

Object? _decode(String json) {
  try {
    return jsonDecode(json);
  } on FormatException {
    throw _invalidBundle;
  }
}

Map<String, dynamic> _record(Object? value, Set<String> fields) {
  if (value is! Map<String, dynamic> ||
      value.length != fields.length || !fields.every(value.containsKey)) {
    throw _invalidBundle;
  }
  return value;
}

String _text(Object? value, int maxLength) {
  if (value is! String || value.isEmpty || value.length > maxLength ||
      value.trim() != value) {
    throw _invalidBundle;
  }
  return value;
}
