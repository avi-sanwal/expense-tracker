import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('Settings creates separate accounts and a bank-linked debit card safely', (tester) async {
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final accounts = <Map<String, Object?>>[];
    final instruments = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = (args?['arguments'] as List<Object?>?) ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return accounts;
          if (sql.contains('FROM ledger_instruments')) return instruments;
          return <Map<String, Object?>>[];
        case 'insert':
          final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!
              .split(',').map((column) => column.trim()).toList();
          final expressions = RegExp(r'VALUES\s*\(([^)]+)\)', caseSensitive: false)
              .firstMatch(sql)!.group(1)!.split(',').map((value) => value.trim()).toList();
          final row = <String, Object?>{};
          var index = 0;
          for (var i = 0; i < columns.length; i++) {
            final expression = expressions[i];
            if (expression == '?') {
              row[columns[i]] = values[index++];
            } else if (expression.toUpperCase() == 'NULL') {
              row[columns[i]] = null;
            } else {
              throw StateError('Unexpected insert expression: $expression');
            }
          }
          if (sql.contains('INTO ledger_accounts')) {
            accounts.add(row);
          } else if (sql.contains('INTO ledger_instruments')) {
            instruments.add(row);
          } else {
            throw StateError('Unexpected insert');
          }
          return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, onUpdated: () {},
    ))));
    final accountsTile = find.text('Accounts');
    await tester.scrollUntilVisible(accountsTile, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(accountsTile);
    await tester.pumpAndSettle();

    Future<void> addAccount() async {
      await tester.tap(find.text('Add account').last);
      await tester.pumpAndSettle();
    }
    Future<void> chooseType(String type) async {
      await tester.tap(find.byKey(const Key('account-type')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(type).last);
      await tester.pumpAndSettle();
    }
    Future<void> save() async {
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    await addAccount();
    await chooseType('Bank savings');
    for (final number in [
      '1234\u20135678\u20139012\u20133456',
      '1234\u20225678\u20229012\u20223456',
      '1234,5678', '1234:5678', '(1234)5678', '1234a5678',
      '\u0661\u0662\u0663\u0664,\u0665\u0666\u0667\u0668',
    ]) {
      await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), number);
      await save();
      expect(find.text('Do not include account or card numbers or payment addresses.'), findsOneWidget);
      expect(accounts, isEmpty);
      await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Budget 2025');
      await tester.enterText(find.widgetWithText(TextFormField, 'Institution (optional)'), number);
      await save();
      expect(find.text('Do not include account or card numbers or payment addresses.'), findsOneWidget);
      expect(accounts, isEmpty);
      await tester.enterText(find.widgetWithText(TextFormField, 'Institution (optional)'), '');
    }
    await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Budget 2025');
    await tester.enterText(find.byKey(const Key('account-suffix')), '1234567890123456');
    await save();
    expect(find.text('Enter exactly four digits or leave blank.'), findsOneWidget);
    expect(accounts, isEmpty);
    await tester.enterText(find.byKey(const Key('account-suffix')), '0042');
    await save();
    expect(accounts, hasLength(1));
    expect(accounts.single['suffix'], '0042');
    expect(accounts.single['type'], 'bankSavings');
    expect(accounts.single['alias'], 'Budget 2025');
    final bankId = accounts.single['id'];

    await addAccount();
    await chooseType('Bank current');
    await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Second bank');
    await tester.enterText(find.byKey(const Key('account-suffix')), '0042');
    await tester.pumpAndSettle();
    expect(find.text('This ending is already used. Both records will remain separate.'), findsOneWidget);
    await save();
    expect(accounts, hasLength(2));
    expect(accounts.last['suffix'], '0042');
    expect(accounts.last['id'], isNot(bankId));

    await addAccount();
    await chooseType('Cash');
    await save();
    expect(accounts, hasLength(3));
    expect(accounts.last['type'], 'wallet');
    expect(accounts.last['alias'], 'Cash');
    expect(instruments, isEmpty);

    await tester.tap(find.text('Add debit card'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('card-bank-account')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Budget 2025').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('card-suffix')), '0043');
    await save();
    expect(accounts, hasLength(3));
    expect(instruments, hasLength(1));
    expect(instruments.single['kind'], 'debitCard');
    expect(instruments.single['account_id'], bankId);
    expect(instruments.single['suffix'], '0043');
  });
}
