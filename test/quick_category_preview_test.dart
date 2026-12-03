import 'dart:io';

import 'package:expense_log_app/ui/widgets/quick_log_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('capture Quick Log suggestion and selected category', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')..addFont(Future.value(icons.buffer.asByteData()));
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
      final args = call.arguments as Map<Object?, Object?>? ?? {};
      final sql = args['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) return [
            {'normalized_key': 'sample shop', 'account_id': null,
              'category_id': 'a2ec940d-2627-4951-9263-65035bd72a84', 'origin': 'userWritten'},
          ];
          if (sql.contains('FROM ledger_categories')) return [
            {'id': 'a2ec940d-2627-4951-9263-65035bd72a84',
              'name': 'Sample category', 'primary_label': 'Other', 'is_builtin': 0},
          ];
          return <Map<String, Object?>>[];
        case 'execute': return null;
      }
      throw StateError('Unexpected preview database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
          useMaterial3: true, fontFamily: 'PreviewSans'),
      home: Scaffold(body: Builder(builder: (context) => Center(child: TextButton(
        onPressed: () => showQuickLogSheet(context), child: const Text('Open Quick Log'),
      )))),
    ));
    await tester.tap(find.text('Open Quick Log'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Merchant / Description'), 'Sample shop');
    await tester.enterText(find.widgetWithText(TextFormField, 'Amount (₹)'), '10');
    await tester.ensureVisible(find.text('Suggest category'));
    await tester.tap(find.text('Suggest category'));
    await tester.pumpAndSettle();
    expect(find.text('Suggested category: Sample category'), findsOneWidget);
    await tester.ensureVisible(find.text('Use suggestion'));
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/quick-suggestion.png'));
    await tester.tap(find.text('Use suggestion'));
    await tester.pumpAndSettle();
    expect(find.text('Selected category: Sample category'), findsOneWidget);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/quick-selected.png'));
  });
}
