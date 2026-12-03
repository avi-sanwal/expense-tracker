import 'dart:io';

import 'package:expense_log_app/ui/screens/accounts_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('capture account list and edit forms with sample data', (tester) async {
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

    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return [
            {'id': 'bank', 'type': 'bankSavings', 'currency': 'INR',
             'alias': 'Everyday bank', 'institution': null, 'suffix': '0042'},
            {'id': 'cash', 'type': 'wallet', 'currency': 'INR',
             'alias': 'Cash', 'institution': null, 'suffix': null},
          ];
          if (sql.contains('FROM ledger_instruments')) return [
            {'id': 'card', 'account_id': 'bank', 'kind': 'debitCard',
             'alias': 'Everyday card', 'institution': null, 'suffix': '1234'},
          ];
          return <Map<String, Object?>>[];
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
        fontFamily: 'PreviewSans',
      ),
      home: const AccountsScreen(),
    ));
    await tester.pumpAndSettle();
    await expectLater(find.byType(AccountsScreen), matchesGoldenFile('goldens/account-edit-list.png'));
    final account = find.ancestor(of: find.textContaining('Everyday bank -'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: account, matching: find.byTooltip('Edit account')));
    await tester.pumpAndSettle();
    expect(find.text('Edit account'), findsOneWidget);
    expect(find.text('Account type: Bank savings'), findsOneWidget);
    await expectLater(find.byType(Scaffold).last, matchesGoldenFile('goldens/account-edit-form.png'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    final card = find.ancestor(of: find.textContaining('Everyday card -'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: card, matching: find.byTooltip('Edit card')));
    await tester.pumpAndSettle();
    expect(find.text('Edit debit card'), findsOneWidget);
    await expectLater(find.byType(Scaffold).last, matchesGoldenFile('goldens/card-edit-form.png'));
  });
}
