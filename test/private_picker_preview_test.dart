import 'dart:io';

import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

void main() {
  testWidgets('capture empty picker and private category form', (tester) async {
    await tester.runAsync(() async {
      final font = await File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytes();
      final loader = FontLoader('PreviewSans')..addFont(Future.value(font.buffer.asByteData()));
      await loader.load();
      final icons = await File(Platform.environment['MATERIAL_ICON_FONT']!).readAsBytes();
      final iconLoader = FontLoader('MaterialIcons')..addFont(Future.value(icons.buffer.asByteData()));
      await iconLoader.load();
    });
    final catalog = installLedgerCategoryAsset();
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
            for (final category in catalog.categories)
              {'id': category.uuid, 'name': category.primaryName, 'primary_label': category.primaryLabel,
                'reporting_label_override': null, 'is_builtin': 1},
          ];
          return <Map<String, Object?>>[];
        case 'execute': return null;
      }
      throw StateError('Unexpected preview database operation');
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    final entry = LedgerEntry(id: 'sample', userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime(2026, 1, 1), sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
          useMaterial3: true, fontFamily: 'PreviewSans'),
      home: Scaffold(body: Builder(builder: (context) => Center(child: TextButton(
        onPressed: () => showTransactionDetailsSheet(context, entry), child: const Text('Open'),
      )))),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('ledger-category')));
    await tester.tap(find.byKey(const Key('ledger-category')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Search categories'), 'Sample unmatched category');
    await tester.pumpAndSettle();
    expect(find.text('No categories found.'), findsOneWidget);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/private-picker-empty.png'));
    await tester.tap(find.text('Add private category'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Name'), findsOneWidget);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/private-picker-create.png'));
  });
}
