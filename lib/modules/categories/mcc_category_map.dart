import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import 'built_in_category_catalog.dart';

class MccCategoryMap {
  static const assetPath = 'assets/rules/mcc_category_map.json';
  static const supportedVersion = 1;
  static final _mccPattern = RegExp(r'^\d{4}$');
  static final _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  final Map<String, String> _categoryUuidsByMcc;

  MccCategoryMap._(Map<String, String> categoryUuidsByMcc)
      : _categoryUuidsByMcc = Map.unmodifiable(categoryUuidsByMcc);

  static Future<MccCategoryMap> loadFromAsset({
    required BuiltInCategoryCatalog catalog,
  }) async =>
      fromJsonString(
        await rootBundle.loadString(assetPath),
        catalog: catalog,
      );

  static MccCategoryMap fromJsonString(
    String jsonString, {
    required BuiltInCategoryCatalog catalog,
  }) {
    final root = _readMap(jsonDecode(jsonString), 'catalog');
    final version = root['version'];
    if (version is! int || version != supportedVersion) {
      throw FormatException('Unsupported MCC map version "$version"');
    }
    final rawMappings = root['mappings'];
    if (rawMappings is! List || rawMappings.isEmpty) {
      throw const FormatException('mappings must be a non-empty array');
    }

    final knownCategoryUuids = {
      for (final category in catalog.categories)
        category.uuid.toLowerCase(): category.uuid,
    };
    final categoryUuidsByMcc = <String, String>{};
    for (var index = 0; index < rawMappings.length; index++) {
      final mapping = _readMap(rawMappings[index], 'mappings[$index]');
      final mcc = _readString(mapping['mcc'], 'mappings[$index].mcc');
      if (!_mccPattern.hasMatch(mcc)) {
        throw FormatException('mappings[$index].mcc must be four digits');
      }
      if (categoryUuidsByMcc.containsKey(mcc)) {
        throw FormatException('MCC "$mcc" is mapped more than once');
      }
      final categoryUuid = _readString(
        mapping['category_uuid'],
        'mappings[$index].category_uuid',
      );
      if (!_uuidPattern.hasMatch(categoryUuid)) {
        throw FormatException(
          'mappings[$index].category_uuid must be a valid UUID',
        );
      }
      final knownCategoryUuid = knownCategoryUuids[categoryUuid.toLowerCase()];
      if (knownCategoryUuid == null) {
        throw FormatException(
          'mappings[$index] references an unknown built-in category UUID',
        );
      }
      categoryUuidsByMcc[mcc] = knownCategoryUuid;
    }

    return MccCategoryMap._(categoryUuidsByMcc);
  }

  String? categoryUuidFor(String mcc) {
    if (!_mccPattern.hasMatch(mcc)) {
      throw const FormatException('MCC must contain exactly four digits');
    }
    return _categoryUuidsByMcc[mcc];
  }
}

Map<String, dynamic> _readMap(Object? value, String field) {
  if (value is Map<String, dynamic>) return value;
  throw FormatException('$field must be an object');
}

String _readString(Object? value, String field) {
  if (value is String && value.isNotEmpty) return value;
  throw FormatException('$field must be a non-empty string');
}
