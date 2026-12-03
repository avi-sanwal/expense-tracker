import 'dart:convert';

import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads the reviewed v1 built in category catalog', () async {
    final catalog = await BuiltInCategoryCatalog.loadFromAsset();

    expect(catalog.groups, hasLength(10));
    expect(catalog.categories, hasLength(97));
    expect(
      catalog.categories.map((category) => category.uuid).toSet(),
      hasLength(97),
    );
    final loanCharges = catalog.categories.singleWhere(
      (category) => category.primaryName == 'Loan Interest & Fees',
    );
    expect(loanCharges.uuid, 'bc9e663e-44f8-47cc-9728-85be6811aa16');
    expect(loanCharges.primaryLabel, 'Loans, Taxes & Finance');
    expect(loanCharges.synonyms, isNot(contains('emi')));
    expect(
      catalog.categories
          .expand((category) => category.labels)
          .toSet()
          .difference(catalog.groups.map((group) => group.name).toSet()),
      isEmpty,
    );
  });

  test('rejects a catalog with an invalid top level shape', () {
    expect(
      () => BuiltInCategoryCatalog.fromJsonString('[]'),
      throwsFormatException,
    );
  });

  test('rejects an unsupported catalog schema version', () {
    final json = _catalogJson(
      categories: [_category()],
      schemaVersion: '2.0.0',
    );

    expect(
      () => BuiltInCategoryCatalog.fromJsonString(json),
      throwsFormatException,
    );
  });

  test('parsed category synonyms cannot be changed', () {
    final catalog = BuiltInCategoryCatalog.fromJsonString(
      _catalogJson(categories: [_category()]),
    );

    expect(
      () => catalog.categories.first.synonyms.add('new synonym'),
      throwsUnsupportedError,
    );
  });

  test('rejects duplicate category UUIDs', () {
    final json = _catalogJson(
      categories: [
        _category(uuid: '123e4567-e89b-42d3-a456-426614174000'),
        _category(uuid: '123e4567-e89b-42d3-a456-426614174000'),
      ],
    );

    expect(
      () => BuiltInCategoryCatalog.fromJsonString(json),
      throwsFormatException,
    );
  });

  test('rejects unknown category labels and missing primary labels', () {
    final unknownLabel = _catalogJson(
      categories: [_category(labels: ['Unknown'])],
    );
    final missingPrimary = _catalogJson(
      categories: [_category(labels: ['Food & Dining'], primaryLabel: 'Other')],
    );

    expect(
      () => BuiltInCategoryCatalog.fromJsonString(unknownLabel),
      throwsFormatException,
    );
    expect(
      () => BuiltInCategoryCatalog.fromJsonString(missingPrimary),
      throwsFormatException,
    );
  });
}

String _catalogJson({
  required List<Map<String, Object>> categories,
  String schemaVersion = '1.0.0',
}) => '''
{
  "schema_version": "$schemaVersion",
  "outer_labels": ${jsonEncode(_groups)},
  "categories": ${jsonEncode(categories)}
}
''';

const _groups = [
  {'id': 'food', 'name': 'Food & Dining', 'description': 'Food'},
  {
    'id': 'groceries',
    'name': 'Groceries & Essentials',
    'description': 'Groceries',
  },
  {'id': 'travel', 'name': 'Travel & Commute', 'description': 'Travel'},
  {'id': 'home', 'name': 'Home & Utilities', 'description': 'Home'},
  {'id': 'health', 'name': 'Health & Wellness', 'description': 'Health'},
  {
    'id': 'shopping',
    'name': 'Shopping & Lifestyle',
    'description': 'Shopping',
  },
  {
    'id': 'bills',
    'name': 'Bills, Subscriptions & Tech',
    'description': 'Bills',
  },
  {
    'id': 'insurance',
    'name': 'Insurance & Protection',
    'description': 'Insurance',
  },
  {
    'id': 'finance',
    'name': 'Loans, Taxes & Finance',
    'description': 'Finance',
  },
  {
    'id': 'family',
    'name': 'Family, Kids & Education',
    'description': 'Family',
  },
];

Map<String, Object> _category({
  String uuid = '123e4567-e89b-42d3-a456-426614174001',
  List<String> labels = const ['Food & Dining'],
  String primaryLabel = 'Food & Dining',
}) => {
      'uuid': uuid,
      'primary_name': 'Meals',
      'synonyms': ['meal'],
      'labels': labels,
      'primary_label': primaryLabel,
    };
