import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a generated rule can be promoted and cannot replace a user-owned rule',
    () async {
      await HeuristicCategoriser.loadFromAsset();
      final previousFactory = databaseFactoryOrNull;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('com.tekartik.sqflite');
      final rows = <String, Map<String, Object?>>{};
      databaseFactory = databaseFactorySqflitePlugin;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map<Object?, Object?>?;
        final sql = args?['sql'] as String? ?? '';
        final values = List<Object?>.from(args?['arguments'] as List? ?? []);
        switch (call.method) {
          case 'getDatabasesPath':
            return '/sample';
          case 'openDatabase':
            return {'id': 1};
          case 'query':
            if (sql == 'PRAGMA user_version')
              return [
                {'user_version': 1},
              ];
            if (sql.contains('FROM learned_rules')) {
              return [
                for (final row in rows.values)
                  if (values.isEmpty || row['keyword'] == values.single) row,
              ];
            }
            break;
          case 'execute':
            return null;
          case 'insert':
            final columns = RegExp(r'\(([^)]+)\)')
                .firstMatch(sql)!
                .group(1)!
                .split(',')
                .map((name) => name.trim());
            final rule = Map<String, Object?>.fromIterables(columns, values);
            final keyword = rule['keyword'] as String;
            if (rows.containsKey(keyword)) {
              expect(sql, startsWith('INSERT OR REPLACE'));
            }
            rows[keyword] = rule;
            return 1;
          case 'update':
            final keyword = values.first as String;
            if (sql.contains('COLLATE NOCASE')) return 0;
            if (rows[keyword]?['origin'] != values.last) return 0;
            rows.remove(keyword);
            return 1;
        }
        throw StateError('Unexpected database call: ${call.method}');
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        databaseFactory = previousFactory;
      });

      final db = AppDatabase.instance;
      await db.saveModelGeneratedRule('Blue Finch', 'Shopping');
      await db.saveModelGeneratedRule('blue finch', 'Shopping');
      expect((await db.getCategoryRules()).modelGenerated, {
        'blue finch': 'Shopping',
      });
      await db.saveUserOwnedRule('Blue Finch', 'Health');
      await expectLater(
        db.saveModelGeneratedRule('blue finch', 'Transport'),
        throwsA(isA<CategoryRuleConflictException>()),
      );
      await expectLater(
        db.deleteModelGeneratedRule('blue finch'),
        throwsA(isA<CategoryRuleConflictException>()),
      );

      final rules = await db.getCategoryRules();
      expect(rules.userOwned, {'blue finch': 'Health'});
      expect(rules.modelGenerated, isEmpty);
      await db.deleteUserOwnedRule('blue finch');
      expect((await db.getCategoryRules()).userOwned, isEmpty);
    },
  );
}
