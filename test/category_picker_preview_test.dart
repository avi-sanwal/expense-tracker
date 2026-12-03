import 'dart:io';

import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/ui/widgets/category_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('capture shared synonym category results', (tester) async {
    late BuiltInCategoryCatalog catalog;
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')
        ..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')
        ..addFont(Future.value(icons.buffer.asByteData()));
      await iconLoader.load();
      final json = await File(BuiltInCategoryCatalog.assetPath).readAsString();
      catalog = BuiltInCategoryCatalog.fromJsonString(json);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final categories = <LedgerCategory>[
      for (final category in catalog.categories)
        (id: category.uuid, name: category.primaryName,
         primaryLabel: category.primaryLabel, reportingLabelOverride: null,
         isBuiltIn: true),
    ];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
        fontFamily: 'PreviewSans',
      ),
      home: Scaffold(
        appBar: AppBar(title: const Text('Choose category')),
        body: CategoryPicker(
          catalog: catalog,
          categories: categories,
          selectedId: null,
          onSelected: (_) {},
        ),
      ),
    ));
    await tester.enterText(find.widgetWithText(TextField, 'Search categories'), 'flipkart');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Electronics & Gadgets'), findsOneWidget);
    expect(find.text('General Online Marketplace'), findsOneWidget);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/category-picker-preview.png'),
    );
    await tester.enterText(find.widgetWithText(TextField, 'Search categories'), 'unmatched category sample');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('No categories found.'), findsOneWidget);
    expect(find.text('Clear search'), findsOneWidget);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/category-picker-empty.png'),
    );
  });
}
