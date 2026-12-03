import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/telemetry_config.dart';
import 'package:expense_log_app/models/transaction_item.dart';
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
    final queued = <Map<String, Object?>>[];
    String? receiver;
    var nextQueueId = 0;

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      final values = List<Object?>.from(arguments?['arguments'] as List? ?? []);
      try {
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences')) {
            return [{'setup_completed': 1, 'setup_step': 'welcome', 'telemetry_endpoint': receiver}];
          }
          if (sql.contains('FROM transactions')) {
            throw StateError('Unexpected transaction query: $sql');
          }
          if (sql.contains('FROM analytics_queue')) return queued;
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('UPDATE app_preferences')) {
            receiver = values.first as String?;
            return 1;
          }
          if (sql.startsWith('DELETE')) {
            if (sql.contains('FROM transactions')) {
              return finalCategories.remove(values.first as int) == null ? 0 : 1;
            }
            final before = queued.length;
            if (sql.contains('transaction_id')) {
              queued.removeWhere((row) => row['transaction_id'] == values.single);
            } else {
              queued.removeWhere((row) => values.contains(row['id']));
            }
            return before - queued.length;
          }
          final assignments = RegExp(r'SET (.+) WHERE').firstMatch(sql)!.group(1)!.split(',');
          final categoryIndex = assignments.indexWhere((entry) => entry.trim().startsWith('final_category'));
          finalCategories[values[assignments.length] as int] = values[categoryIndex] as String;
          return 1;
        case 'insert':
          final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!.split(',');
          final row = <String, Object?>{'id': ++nextQueueId};
          for (var i = 0; i < columns.length; i++) {
            row[columns[i].trim()] = values[i];
          }
          queued.add(row);
          return nextQueueId;
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
      } catch (error) {
        throw StateError('Mock failed for ${call.method}: $sql; $values; $error');
      }
    });
    addTearDown(() {
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    TransactionItem transaction(int id) => TransactionItem(
          id: id,
          amount: 500,
          type: TransactionType.expense,
          merchant: 'Sample merchant',
          source: 'manual',
          timestamp: DateTime(2026, 1, 1),
          autoCategory: 'Food',
          finalCategory: finalCategories[id]!,
          isCorrected: finalCategories[id] != 'Food',
        );
    Future<void> select(int id, String category) {
      final original = transaction(id);
      return AppDatabase.instance.updateTransaction(
        original: original,
        edited: original.copyWith(finalCategory: category, isCorrected: category != original.autoCategory),
      );
    }
    Future<List<String>> categories() async =>
        (await AppDatabase.instance.getQueuedAnalytics()).map((event) => event.correctedCategory).toList();

    await select(1, 'Groceries');
    expect(finalCategories[1], 'Groceries');
    expect(await categories(), isEmpty, reason: 'category edits work without telemetry');
    if (TelemetryConfig.endpoint == null) return;
    await AppDatabase.instance.setTelemetryEnabled(true);
    await select(1, 'Food');

    final observed = <String, Object?>{};
    await select(1, 'Food');
    observed['unchanged'] = await categories();
    await select(1, 'Groceries');
    observed['correction'] = await categories();
    final oldId = (await AppDatabase.instance.getQueuedAnalytics()).last.id;
    await select(2, 'Health');
    observed['independent'] = await categories();
    await select(1, 'Transport');
    observed['replacement'] = await categories();
    await AppDatabase.instance.clearAnalyticsQueue([oldId]);
    observed['acknowledge_old'] = await categories();
    await select(1, 'Food');
    observed['reversed_category'] = finalCategories[1];
    observed['reversal'] = await categories();
    await select(2, 'Health');
    observed['repeated'] = await categories();
    await AppDatabase.instance.deleteTransaction(transaction(2));
    observed['deleted'] = !finalCategories.containsKey(2);
    observed['delete_queue'] = await categories();
    expect(observed, {
      'unchanged': [],
      'correction': ['Groceries'],
      'independent': ['Groceries', 'Health'],
      'replacement': ['Health', 'Transport'],
      'acknowledge_old': ['Health', 'Transport'],
      'reversed_category': 'Food',
      'reversal': ['Health'],
      'repeated': ['Health'],
      'deleted': true,
      'delete_queue': [],
    });
  });
}
