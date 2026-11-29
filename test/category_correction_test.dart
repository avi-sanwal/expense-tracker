import 'package:expense_log_app/core/db/app_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('analytics is queued only for a changed category differing from the prediction', () async {
    final oldFactory = databaseFactoryOrNull;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var finalCategory = 'Food';
    final queued = <List<Object?>>[];

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM transactions')) {
            return [{'id': 1, 'final_category': finalCategory, 'auto_category': 'Food'}];
          }
          return <Map<String, Object?>>[];
        case 'update':
          final values = List<Object?>.from(arguments?['arguments'] as List);
          finalCategory = values.first as String;
          return 1;
        case 'insert':
          queued.add(List<Object?>.from(arguments?['arguments'] as List));
          return queued.length;
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    Future<void> select(String category) => AppDatabase.instance.updateTransactionCategory(
          id: 1,
          newCategory: category,
          autoCategory: 'Food',
          scrubbedToken: 'sample',
        );

    await select('Food');
    expect(queued, isEmpty, reason: 'selecting the prediction is not a correction');

    await select('Groceries');
    expect(queued, hasLength(1), reason: 'a new correction should be queued');
    expect(queued.single, containsAll(['sample', 'Food', 'Groceries']));

    await select('Groceries');
    expect(queued, hasLength(1), reason: 'repeating a correction is not a new event');

    await select('Food');
    expect(finalCategory, 'Food', reason: 'a correction can be reversed');
    expect(queued, hasLength(1), reason: 'returning to the prediction is not a correction');
  });
}
