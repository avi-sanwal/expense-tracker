import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BuiltInCategoryCatalog catalog;

  setUpAll(() async {
    catalog = await BuiltInCategoryCatalog.loadFromAsset();
  });

  test('browses categories by validated group labels', () {
    final foodCategories = catalog.categoriesInGroup('Food & Dining');
    final groceryCategories =
        catalog.categoriesInGroup('Groceries & Essentials');

    expect(
      foodCategories.any(
        (category) => category.primaryName == 'Street Food & Snacks',
      ),
      isTrue,
    );
    expect(
      groceryCategories.any(
        (category) => category.primaryName == 'Street Food & Snacks',
      ),
      isTrue,
    );
    expect(
      () => catalog.categoriesInGroup('Unknown Group'),
      throwsArgumentError,
    );
  });

  test(
    'searches primary names case-insensitively with collapsed whitespace',
    () {
      final results =
          catalog.searchCategories('  general   online marketplace  ');

      expect(
        results.map((category) => category.primaryName),
        ['General Online Marketplace'],
      );
    },
  );

  test(
    'shared search aliases return every matching category once in catalog order',
    () {
      final results = catalog.searchCategories('  FLIPKART  ');

      expect(
        results.map((category) => category.primaryName),
        ['Electronics & Gadgets', 'General Online Marketplace'],
      );
      expect(
        results.map((category) => category.uuid).toSet(),
        hasLength(results.length),
      );
    },
  );

  test(
    'empty search returns the full catalog and unknown search returns no results',
    () {
      expect(
        catalog.searchCategories('   '),
        hasLength(catalog.categories.length),
      );
      expect(catalog.searchCategories('no matching category'), isEmpty);
    },
  );
}
