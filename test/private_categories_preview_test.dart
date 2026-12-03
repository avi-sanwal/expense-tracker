import 'dart:io';

import 'package:expense_log_app/ui/screens/categories_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('capture private category management', (tester) async {
    final catalog = installLedgerCategoryAsset();
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')
        ..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')
        ..addFont(Future.value(icons.buffer.asByteData()));
      await iconLoader.load();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_categories')) return [
            {'id': 'private', 'name': 'Music lessons', 'primary_label': 'Family', 'is_builtin': 0, 'reporting_label_override': null},
            for (final category in catalog.categories)
              {'id': category.uuid, 'name': category.primaryName, 'primary_label': category.primaryLabel, 'is_builtin': 1, 'reporting_label_override': null},
          ];
          return <Map<String, Object?>>[];
        case 'execute': return null;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previous;
    });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
        fontFamily: 'PreviewSans',
      ),
      home: const CategoriesScreen(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Music lessons'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Search built-in categories'), findsOneWidget);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/private-categories-preview.png'),
    );
    final privateRow = find.byKey(const ValueKey('category-private'));
    await tester.tap(find.descendant(of: privateRow, matching: find.byTooltip('Edit reporting label: Music lessons')));
    await tester.pumpAndSettle();
    expect(find.text('Picker name stays the same'), findsOneWidget);
    await expectLater(
      find.byType(AlertDialog),
      matchesGoldenFile('goldens/private-categories-reporting.png'),
    );
  });
}
