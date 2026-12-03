import 'dart:convert';

import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categories/mcc_category_map.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BuiltInCategoryCatalog catalog;

  setUpAll(() async {
    catalog = await BuiltInCategoryCatalog.loadFromAsset();
  });

  test('loads known mappings offline and returns null for unknown MCCs', () async {
    final map = await MccCategoryMap.loadFromAsset(catalog: catalog);

    expect(
      map.categoryUuidFor('5411'),
      '1f20ac9a-55b0-5f79-8b0f-bf7deeb36784',
    );
    expect(map.categoryUuidFor('0000'), isNull);
  });

  test('requires MCC keys to contain exactly four digits', () {
    final map = MccCategoryMap.fromJsonString(
      _mapJson([_mapping('5411', '1f20ac9a-55b0-5f79-8b0f-bf7deeb36784')]),
      catalog: catalog,
    );

    for (final mcc in ['541', '54111', '5a11']) {
      expect(() => map.categoryUuidFor(mcc), throwsFormatException);
    }
    for (final mcc in ['541', '54111', '5a11']) {
      expect(
        () => MccCategoryMap.fromJsonString(
          _mapJson([
            _mapping(mcc, '1f20ac9a-55b0-5f79-8b0f-bf7deeb36784'),
          ]),
          catalog: catalog,
        ),
        throwsFormatException,
      );
    }
  });

  test('rejects duplicate MCC entries', () {
    final json = _mapJson([
      _mapping('5411', '1f20ac9a-55b0-5f79-8b0f-bf7deeb36784'),
      _mapping('5411', 'b6dae96c-ead9-5340-8357-4a2d5aa04275'),
    ]);

    expect(
      () => MccCategoryMap.fromJsonString(json, catalog: catalog),
      throwsFormatException,
    );
  });

  test('rejects malformed mappings and unknown category UUIDs', () {
    final malformed = _mapJson([
      {'mcc': '5411'},
    ]);
    final unknownCategory = _mapJson([
      _mapping('5411', '00000000-0000-4000-8000-000000000000'),
    ]);

    expect(
      () => MccCategoryMap.fromJsonString(malformed, catalog: catalog),
      throwsFormatException,
    );
    expect(
      () => MccCategoryMap.fromJsonString(unknownCategory, catalog: catalog),
      throwsFormatException,
    );
  });
}

Map<String, String> _mapping(String mcc, String categoryUuid) => {
      'mcc': mcc,
      'category_uuid': categoryUuid,
    };

String _mapJson(List<Map<String, String>> mappings) => jsonEncode({
      'version': 1,
      'mappings': mappings,
    });
