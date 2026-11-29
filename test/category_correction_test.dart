import 'package:expense_log_app/core/db/app_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('queued corrections follow each transaction through changes and reversals', () async {
    final oldFactory = databaseFactoryOrNull;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final finalCategories = {1: 'Food', 2: 'Food'};
    final queued = <Map<String, Object?>>[
      {
        'id': 1,
        'keyword_token': 'legacy',
        'predicted_category': 'Food',
        'corrected_category': 'Legacy',
        'timestamp': '2026-01-01T00:00:00',
      },
    ];
    var nextQueueId = 1;

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      final values = List<Object?>.from(arguments?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM transactions')) {
            final id = values.single as int;
            final category = finalCategories[id];
            return category == null ? <Map<String, Object?>>[] : [
              {'id': id, 'final_category': category, 'auto_category': 'Food'},
            ];
          }
          if (sql.contains('FROM analytics_queue')) return queued;
          return <Map<String, Object?>>[];
        case 'update':
          finalCategories[values.last as int] = values.first as String;
          return 1;
        case 'insert':
          final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!.split(',');
          final row = <String, Object?>{'id': ++nextQueueId};
          for (var i = 0; i < columns.length; i++) {
            row[columns[i].trim()] = values[i];
          }
          queued.add(row);
          return nextQueueId;
        case 'delete':
          final before = queued.length;
          if (sql.contains('transaction_id')) {
            queued.removeWhere((row) => row['transaction_id'] == values.single);
          } else {
            queued.removeWhere((row) => values.contains(row['id']));
          }
          return before - queued.length;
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

    Future<void> select(int id, String category) => AppDatabase.instance.updateTransactionCategory(
          id: id,
          newCategory: category,
          autoCategory: 'Food',
          scrubbedToken: 'sample',
        );
    Future<List<String>> categories() async =>
        (await AppDatabase.instance.getQueuedAnalytics()).map((event) => event.correctedCategory).toList();

    await select(1, 'Food');
    expect(await categories(), ['Legacy'], reason: 'selecting the prediction is not a correction');
    await select(1, 'Groceries');
    expect(await categories(), ['Legacy', 'Groceries']);
    final oldId = (await AppDatabase.instance.getQueuedAnalytics()).last.id!;
    await select(2, 'Health');
    expect(await categories(), ['Legacy', 'Groceries', 'Health'], reason: 'transactions with the same token remain independent');
    await select(1, 'Transport');
    expect(await categories(), ['Legacy', 'Health', 'Transport'], reason: 'a newer correction replaces the unsent older one');
    await AppDatabase.instance.clearAnalyticsQueue([oldId]);
    expect(await categories(), ['Legacy', 'Health', 'Transport'], reason: 'clearing an earlier snapshot must not erase its replacement');
    await select(1, 'Food');
    expect(finalCategories[1], 'Food', reason: 'a correction can be reversed');
    expect(await categories(), ['Legacy', 'Health'], reason: 'reversal removes only its own unsent correction and preserves unlinked legacy events');
    await select(2, 'Health');
    expect(await categories(), ['Legacy', 'Health'], reason: 'repeating a correction is not a new event');
  });
}
