import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  testWidgets('edit account and card preserves identity and detects stale changes', (tester) async {
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    const notificationChannel = MethodChannel('com.expenselog/notifications_control');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final platformCalls = <String>[];
    final accounts = <Map<String, Object?>>[
      {'id': 'bank', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'First bank',
        'institution': null, 'suffix': '0042'},
      {'id': 'other', 'type': 'bankCurrent', 'currency': 'INR', 'alias': 'Other bank',
        'institution': null, 'suffix': '1234'},
    ];
    final cards = <Map<String, Object?>>[
      {'id': 'card', 'account_id': 'bank', 'kind': 'debitCard', 'alias': 'Sample card',
        'institution': null, 'suffix': '0043'},
    ];
    var stale = false;
    List<Object?>? lastUpdateValues;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      platformCalls.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = (args?['arguments'] as List<Object?>?) ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return accounts.map(Map<String, Object?>.of).toList();
          if (sql.contains('FROM ledger_instruments')) return cards.map(Map<String, Object?>.of).toList();
          return <Map<String, Object?>>[];
        case 'update':
          lastUpdateValues = List<Object?>.of(values);
          if (stale) return 0;
          final rows = sql.startsWith('UPDATE ledger_accounts') ? accounts : cards;
          final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
              .firstMatch(sql)!.group(1)!.split(',');
          final placeholderCount = assignments.where((part) => part.split('=')[1].trim() == '?').length;
          final row = rows.singleWhere((row) => row['id'] == values[placeholderCount]);
          var valueIndex = 0;
          for (final assignment in assignments) {
            final parts = assignment.split('=');
            final expression = parts[1].trim();
            if (expression == '?') {
              row[parts[0].trim()] = values[valueIndex++];
            } else if (expression.toUpperCase() == 'NULL') {
              row[parts[0].trim()] = null;
            } else {
              throw StateError('Unexpected update expression');
            }
          }
          return 1;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(databaseChannel, null);
      messenger.setMockMethodCallHandler(notificationChannel, null);
      databaseFactory = previousFactory;
    });

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, onUpdated: () {},
    ))));
    await tester.scrollUntilVisible(find.text('Accounts'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Accounts'));
    await tester.pumpAndSettle();
    expect(find.text('Add account'), findsOneWidget);
    expect(find.text('Add debit card'), findsOneWidget);

    Future<void> save() async {
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }
    final firstRow = find.ancestor(of: find.textContaining('First bank -'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: firstRow, matching: find.byTooltip('Edit account')));
    await tester.pumpAndSettle();
    expect(find.text('Edit account'), findsOneWidget);
    const warning = 'This ending is already used. Both records will remain separate.';
    expect(find.text(warning), findsNothing);
    await tester.enterText(find.byKey(const Key('account-suffix')), '1234');
    await tester.pumpAndSettle();
    expect(find.text(warning), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Renamed bank');
    await save();
    expect(accounts.first['alias'], 'Renamed bank');
    expect(accounts.first['suffix'], '1234');
    expect(accounts.first['id'], 'bank');
    expect(accounts.first['type'], 'bankSavings');
    expect(accounts.first['currency'], 'INR');

    final cardRow = find.ancestor(of: find.textContaining('Sample card -'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: cardRow, matching: find.byTooltip('Edit card')));
    await tester.pumpAndSettle();
    expect(find.text('Edit debit card'), findsOneWidget);
    expect(find.text(warning), findsNothing);
    await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Renamed card');
    await save();
    expect(cards.single['alias'], 'Renamed card');
    expect(cards.single['id'], 'card');
    expect(cards.single['kind'], 'debitCard');
    expect(cards.single['account_id'], 'bank');
    expect(cards.single['suffix'], '0043');

    final renamed = find.ancestor(of: find.textContaining('Renamed card -'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: renamed, matching: find.byTooltip('Edit card')));
    await tester.pumpAndSettle();
    stale = true;
    await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Stale edit');
    await save();
    expect(find.text('This record changed. Close and reopen it.'), findsOneWidget);
    expect(find.text('Stale edit'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
    expect(cards.single['alias'], 'Renamed card');
    cards.single['alias'] = 'Updated elsewhere';
    stale = false;
    await tester.pageBack();
    await tester.pumpAndSettle();
    final refreshed = find.ancestor(of: find.textContaining('Updated elsewhere -'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: refreshed, matching: find.byTooltip('Edit card')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(find.widgetWithText(TextFormField, 'Alias (optional)'))
        .controller!.text, 'Updated elsewhere');
    await tester.enterText(find.widgetWithText(TextFormField, 'Alias (optional)'), 'Fresh edit');
    await save();
    expect(cards.single['alias'], 'Fresh edit');
    expect(lastUpdateValues, contains('Updated elsewhere'));
    expect(cards.single['account_id'], 'bank');
    expect(platformCalls, isEmpty);
  });
}
