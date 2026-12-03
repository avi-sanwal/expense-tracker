import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_category_rule.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('approved rules use one global and one account slot with explicit replacement', () async {
    final fixture = _RuleDatabase();
    final repository = LedgerRepository(await fixture.open());
    final global = LedgerCategoryRule(key: '  Sample   Merchant ', accountId: null,
        categoryId: 'one', origin: LedgerCategoryRuleOrigin.userWritten);
    await repository.createCategoryRule(global);
    final saved = (await repository.categoryRules()).single;
    expect(saved.key, 'sample merchant');
    await expectLater(repository.createCategoryRule(LedgerCategoryRule(
      key: 'sample merchant', accountId: null, categoryId: 'two',
      origin: LedgerCategoryRuleOrigin.userVerified,
    )), throwsStateError);
    final scoped = LedgerCategoryRule(key: 'sample merchant', accountId: 'account',
        categoryId: 'two', origin: LedgerCategoryRuleOrigin.userVerified);
    await repository.createCategoryRule(scoped);
    final replacement = LedgerCategoryRule(key: 'sample merchant', accountId: null,
        categoryId: 'two', origin: LedgerCategoryRuleOrigin.userVerified);
    await repository.replaceCategoryRule(expected: saved, replacement: replacement);
    await expectLater(repository.replaceCategoryRule(expected: saved, replacement: global), throwsStateError);
    expect((await LedgerRepository(await fixture.openAgain()).categoryRules()).map((r) => r.categoryId),
        unorderedEquals(['two', 'two']));
  });

  test('rejects invalid keys and preserves referenced categories', () async {
    final fixture = _RuleDatabase();
    final repository = LedgerRepository(await fixture.open());
    for (final key in ['', '   ', 'Card 123456789', 'x' * 257]) {
      await expectLater(repository.createCategoryRule(LedgerCategoryRule(
        key: key, accountId: null, categoryId: 'one', origin: LedgerCategoryRuleOrigin.userWritten,
      )), throwsArgumentError);
    }
    await repository.createCategoryRule(LedgerCategoryRule(
      key: 'merchant', accountId: null, categoryId: 'one', origin: LedgerCategoryRuleOrigin.userWritten,
    ));
    await expectLater(repository.deleteCustomCategory('one'), throwsA(isA<CustomCategoryInUse>()));
  });
}

class _RuleDatabase {
  final rows = <Map<String, Object?>>[];
  late Database db;
  int nextTransaction = 0;
  Future<Database> openAgain() async => db;

  Future<Database> open() async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'openDatabase': return {'id': 1};
        case 'closeDatabase': return null;
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++nextTransaction};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_category_rules')) return rows.map(Map<String, Object?>.of).toList();
          if (sql.contains('FROM ledger_categories')) return [{'id': 'one'}];
        case 'insert':
          if (sql.contains('INTO ledger_category_rules')) {
            final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!.split(',').map((s) => s.trim()).toList();
            final expressions = RegExp(r'VALUES\s*\(([^)]+)\)', caseSensitive: false).firstMatch(sql)!.group(1)!.split(',');
            var i = 0;
            final row = <String, Object?>{};
            for (var j = 0; j < columns.length; j++) {
              row[columns[j]] = expressions[j].trim() == '?' ? values[i++] : null;
            }
            if (rows.any((r) => r['normalized_key'] == row['normalized_key'] && r['account_id'] == row['account_id'])) {
              throw PlatformException(code: 'sqlite_error');
            }
            rows.add(row);
            return 1;
          }
        case 'update':
          if (sql.startsWith('UPDATE ledger_category_rules')) {
            final category = values[0];
            final origin = values[1];
            final key = values[2];
            final account = sql.contains('account_id IS NULL') ? null : values[3];
            final offset = account == null ? 3 : 4;
            final matches = rows.where((r) => r['normalized_key'] == key && r['account_id'] == account &&
                r['category_id'] == values[offset] && r['origin'] == values[offset + 1]);
            if (matches.isEmpty) return 0;
            matches.single['category_id'] = category;
            matches.single['origin'] = origin;
            return 1;
          }
          if (sql.startsWith('DELETE FROM ledger_categories')) return 0;
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    db = await openDatabase('/sample/category-rules.db');
    addTearDown(() async { await db.close(); messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    return db;
  }
}
