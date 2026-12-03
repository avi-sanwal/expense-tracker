import 'package:expense_log_app/core/db/app_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preserves newer schemas and initializes a fresh release database', () async {
    final previousFactory = databaseFactoryOrNull;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final openedPaths = <Object?>[];
    final statements = <String>[];
    final tables = <String, List<Map<String, Object?>>>{};
    final tableName = RegExp(r'^(?:CREATE TABLE|INSERT INTO) (\w+)');
    var userVersion = 2;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final name = tableName.firstMatch(sql.trimLeft())?.group(1);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          openedPaths.add(args?['path']);
          return {'id': 1};
        case 'closeDatabase':
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') {
            return [{'user_version': userVersion}];
          }
          final queriedTable = RegExp(r'FROM (\w+)').firstMatch(sql)?.group(1);
          return tables[queriedTable] ?? (throw StateError('Unexpected query: $sql'));
        case 'execute':
          statements.add(sql);
          if (name != null) tables[name] = [];
          return null;
        case 'update':
          if (sql.startsWith('UPDATE ledger_categories')) return 0;
          throw StateError('Unexpected update: $sql');
        case 'insert':
          final values = args?['arguments'] as List;
          final row = switch (name) {
            'app_preferences' => <String, Object?>{
                'id': values[0],
                'setup_completed': values[1],
                'setup_step': 'welcome',
              },
            'targets' => <String, Object?>{
                'id': values[0],
                'monthly_limit': values[1],
                'yearly_limit': values[2],
              },
            'ledger_categories' => <String, Object?>{
                'id': values[0],
                'name': values[1],
                'primary_label': values[2],
              },
            _ => throw StateError('Unexpected insert: $sql'),
          };
          tables[name]!.add(row);
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final db = AppDatabase.instance;
    await expectLater(db.database, throwsStateError);
    expect(statements, isNot(contains(startsWith('PRAGMA user_version ='))));
    expect(tables, isEmpty);

    userVersion = 0;
    final preferences = await db.getAppPreferences();
    final activePath = join('/sample', 'expense_tracker.db');
    expect(openedPaths, [activePath, activePath]);
    expect(statements, contains('PRAGMA user_version = 1'));
    expect(tables.keys, unorderedEquals([
      'transactions',
      'learned_rules',
      'targets',
      'bank_templates',
      'analytics_queue',
      'app_preferences',
      'ledger_categories',
      'ledger_accounts',
      'ledger_category_rules',
      'ledger_instruments',
      'ledger_entries',
      'ledger_payment_components',
      'ledger_refund_links',
      'ledger_duplicate_reviews',
      'ledger_transfers',
    ]));
    expect(preferences.setupCompleted, isFalse);
    expect(preferences.telemetryEnabled, isFalse);
    expect(preferences.merchantLookupChoice, isNull);
    expect(preferences.merchantShareChoice, isNull);
    expect(statements, contains(contains('merchant_lookup_choice TEXT CHECK')));
    expect(statements, contains(contains('merchant_share_choice TEXT CHECK')));
    expect(await db.getAllTransactions(), isEmpty);
    expect(await db.getQueuedAnalytics(), isEmpty);
    expect(await db.getTargets(), {'monthly': 25000.0, 'yearly': 300000.0});
    expect(tables['targets']?.single['id'], 1);
  });
}
