import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

class BuiltInCategoryGroup {
  final String id;
  final String name;
  final String description;

  const BuiltInCategoryGroup({
    required this.id,
    required this.name,
    required this.description,
  });
}

class BuiltInCategory {
  final String uuid;
  final String primaryName;
  final List<String> synonyms;
  final List<String> labels;
  final String primaryLabel;

  const BuiltInCategory({
    required this.uuid,
    required this.primaryName,
    required this.synonyms,
    required this.labels,
    required this.primaryLabel,
  });
}

class BuiltInCategoryCatalog {
  static const assetPath = 'assets/categories/built_in_categories.json';
  static const supportedSchemaVersion = '1.0.0';
  static final _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  final String schemaVersion;
  final List<BuiltInCategoryGroup> groups;
  final List<BuiltInCategory> categories;

  const BuiltInCategoryCatalog._({
    required this.schemaVersion,
    required this.groups,
    required this.categories,
  });

  static Future<BuiltInCategoryCatalog> loadFromAsset() async =>
      fromJsonString(await rootBundle.loadString(assetPath));

  List<BuiltInCategory> categoriesInGroup(String groupName) {
    if (!groups.any((group) => group.name == groupName)) {
      throw ArgumentError.value(
        groupName,
        'groupName',
        'Unknown category group',
      );
    }
    return List.unmodifiable(
      categories.where((category) => category.labels.contains(groupName)),
    );
  }

  List<BuiltInCategory> searchCategories(String query) {
    final normalizedQuery = _normalizeSearchText(query);
    if (normalizedQuery.isEmpty) return List.unmodifiable(categories);

    return List.unmodifiable(categories.where((category) {
      if (_normalizeSearchText(category.primaryName).contains(normalizedQuery)) {
        return true;
      }
      return category.synonyms.any(
        (synonym) => _normalizeSearchText(synonym).contains(normalizedQuery),
      );
    }));
  }

  static BuiltInCategoryCatalog fromJsonString(String jsonString) {
    final decoded = jsonDecode(jsonString);
    final root = _readMap(decoded, 'catalog');
    final version = _readNonBlankString(
      root['schema_version'],
      'schema_version',
    );
    if (version != supportedSchemaVersion) {
      throw FormatException(
        'Unsupported category catalog schema version "$version"',
      );
    }
    final rawGroups = _readList(root['outer_labels'], 'outer_labels');
    final rawCategories = _readList(root['categories'], 'categories');
    if (rawGroups.length != 10 || rawCategories.isEmpty) {
      throw const FormatException(
        'Catalog must contain 10 groups and at least one category',
      );
    }

    final groups = rawGroups.indexed.map((entry) {
      final index = entry.$1;
      final group = _readMap(entry.$2, 'outer_labels[$index]');
      return BuiltInCategoryGroup(
        id: _readNonBlankString(group['id'], 'outer_labels[$index].id'),
        name: _readNonBlankString(group['name'], 'outer_labels[$index].name'),
        description: _readNonBlankString(
          group['description'],
          'outer_labels[$index].description',
        ),
      );
    }).toList(growable: false);
    _requireUnique(groups.map((group) => group.id), 'group IDs');
    _requireUnique(groups.map((group) => group.name), 'group names');
    final knownLabels = groups.map((group) => group.name).toSet();

    final categories = rawCategories.indexed.map((entry) {
      final index = entry.$1;
      final category = _readMap(entry.$2, 'categories[$index]');
      final uuid = _readNonBlankString(
        category['uuid'],
        'categories[$index].uuid',
      );
      if (!_uuidPattern.hasMatch(uuid)) {
        throw FormatException('categories[$index].uuid is not a valid UUID');
      }
      final labels = _readStringList(
        category['labels'],
        'categories[$index].labels',
      );
      if (labels.isEmpty) {
        throw FormatException('categories[$index].labels must not be empty');
      }
      _requireUnique(labels, 'categories[$index].labels');
      for (final label in labels) {
        if (!knownLabels.contains(label)) {
          throw FormatException('categories[$index] uses unknown label "$label"');
        }
      }
      final primaryLabel = _readNonBlankString(
        category['primary_label'],
        'categories[$index].primary_label',
      );
      if (!knownLabels.contains(primaryLabel) ||
          !labels.contains(primaryLabel)) {
        throw FormatException(
          'categories[$index].primary_label must be one of its known labels',
        );
      }
      return BuiltInCategory(
        uuid: uuid,
        primaryName: _readNonBlankString(
          category['primary_name'],
          'categories[$index].primary_name',
        ),
        synonyms: List.unmodifiable(
          _readStringList(
            category['synonyms'],
            'categories[$index].synonyms',
          ),
        ),
        labels: List.unmodifiable(labels),
        primaryLabel: primaryLabel,
      );
    }).toList(growable: false);
    _requireUnique(
      categories.map((category) => category.uuid.toLowerCase()),
      'category UUIDs',
    );
    _requireUnique(
      categories.map((category) => category.primaryName.toLowerCase()),
      'category names',
    );

    return BuiltInCategoryCatalog._(
      schemaVersion: version,
      groups: List.unmodifiable(groups),
      categories: List.unmodifiable(categories),
    );
  }
}

Map<String, dynamic> _readMap(Object? value, String field) {
  if (value is Map<String, dynamic>) return value;
  throw FormatException('$field must be an object');
}

List<dynamic> _readList(Object? value, String field) {
  if (value is List) return value;
  throw FormatException('$field must be an array');
}

String _readNonBlankString(Object? value, String field) {
  if (value is String && value.trim().isNotEmpty) return value;
  throw FormatException('$field must be a non-empty string');
}

String _normalizeSearchText(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

List<String> _readStringList(Object? value, String field) {
  final values = _readList(value, field);
  return values.indexed.map((entry) {
    final value = entry.$2;
    if (value is String && value.trim().isNotEmpty) {
      return value;
    }
    throw FormatException('$field[${entry.$1}] must be a non-empty string');
  }).toList(growable: false);
}

void _requireUnique(Iterable<String> values, String field) {
  final valuesList = values.toList();
  if (valuesList.toSet().length != valuesList.length) {
    throw FormatException('$field must be unique');
  }
}
