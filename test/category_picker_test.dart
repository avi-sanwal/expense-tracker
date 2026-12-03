import 'dart:ui' show SemanticsFlag;

import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/ui/widgets/category_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('browse, search and select distinct categories', (tester) async {
    final catalog = installLedgerCategoryAsset();
    final matches = catalog.searchCategories('flipkart');
    expect(matches.length, greaterThanOrEqualTo(2));
    final first = matches.first;
    final second = matches[1];
    const privateId = '9e6e1521-bb7b-4df1-9c07-63a95ed87b01';
    final categories = <LedgerCategory>[
      for (final category in catalog.categories)
        (
          id: category.uuid,
          name: category.primaryName,
          primaryLabel: category.primaryLabel,
          reportingLabelOverride: null,
          isBuiltIn: true,
        ),
      (
        id: privateId,
        name: first.primaryName,
        primaryLabel: first.primaryLabel,
        reportingLabelOverride: null,
        isBuiltIn: false,
      ),
    ];
    final selections = <String?>[];
    String? selected = first.uuid;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
      builder: (context, setState) => CategoryPicker(
        catalog: catalog,
        categories: categories,
        selectedId: selected,
        onSelected: (id) => setState(() {
          selected = id;
          selections.add(id);
        }),
      ),
    ))));
    await tester.pumpAndSettle();

    expect(catalog.groups, hasLength(10));
    final pickerScroll = find.descendant(
      of: find.byType(CategoryPicker),
      matching: find.byType(Scrollable),
    ).first;
    for (final group in catalog.groups) {
      await tester.scrollUntilVisible(find.text(group.name), 150, scrollable: pickerScroll);
      expect(find.text(group.name), findsOneWidget);
    }
    await tester.scrollUntilVisible(find.text('Private'), 150, scrollable: pickerScroll);
    expect(find.text('Private'), findsWidgets);

    final search = find.widgetWithText(TextField, 'Search categories');
    await tester.scrollUntilVisible(search, -150, scrollable: pickerScroll);
    await tester.enterText(search, 'flipkart');
    await tester.pumpAndSettle();
    expect(selections, isEmpty, reason: 'Searching must not select a category');
    expect(find.text(first.primaryName), findsOneWidget);
    expect(find.text(second.primaryName), findsOneWidget);
    final firstRow = find.ancestor(of: find.text(first.primaryName), matching: find.byType(ListTile));
    expect(tester.getSemantics(firstRow).hasFlag(SemanticsFlag.isSelected), isTrue);
    await tester.tap(find.text(second.primaryName));
    await tester.pumpAndSettle();
    expect(selections.last, second.uuid);
    await tester.tap(find.text(first.primaryName));
    await tester.pumpAndSettle();
    expect(selections.last, first.uuid);

    await tester.enterText(search, first.primaryName);
    await tester.pumpAndSettle();
    final sameNames = find.byWidgetPredicate(
      (widget) => widget is Text && widget.data == first.primaryName,
    );
    expect(sameNames, findsNWidgets(2));
    Finder rowWithSubtitle(String subtitle) {
      final rows = find.ancestor(of: sameNames, matching: find.byType(ListTile));
      final row = rows.evaluate().where((element) =>
          find.descendant(of: find.byWidget(element.widget), matching: find.text(subtitle)).evaluate().isNotEmpty).single;
      return find.byWidget(row.widget);
    }
    expect(rowWithSubtitle('Built-in'), findsOneWidget);
    expect(rowWithSubtitle('Private'), findsOneWidget);
    await tester.tap(rowWithSubtitle('Private'));
    await tester.pumpAndSettle();
    expect(selections.last, privateId);
    await tester.tap(rowWithSubtitle('Built-in'));
    await tester.pumpAndSettle();
    expect(selections.last, first.uuid);

    final countBeforeEmptySearch = selections.length;
    final semantics = tester.ensureSemantics();
    try {
      await tester.enterText(search, 'unmatched category sample');
      await tester.pumpAndSettle();
      expect(find.text('No categories found.'), findsOneWidget);
      expect(find.ancestor(
        of: find.text('No categories found.'),
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.liveRegion == true,
        ),
      ), findsWidgets);
      expect(find.text('Uncategorized'), findsOneWidget);
      expect(selections, hasLength(countBeforeEmptySearch));
      await tester.tap(find.text('Clear search'));
      await tester.pumpAndSettle();
      expect(find.text('No categories found.'), findsNothing);
      expect(find.text(catalog.groups.first.name), findsOneWidget);
      expect(selections, hasLength(countBeforeEmptySearch));
    } finally {
      semantics.dispose();
    }

    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Uncategorized'));
    await tester.tap(find.text('Uncategorized'));
    await tester.pumpAndSettle();
    expect(selections.last, isNull);
  });
}
