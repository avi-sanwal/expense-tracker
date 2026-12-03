import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('standalone seeding commits and scoped operations join caller rollback',
      () async {
    final catalog = await BuiltInCategoryCatalog.loadFromAsset();
    final previousFactory = databaseFactoryOrNull;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final actions = <String>[];
    var openCount = 0;
    var nextTransactionId = 0;
    int? activeTransactionId;

    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          openCount++;
          return {'id': 1};
        case 'execute':
          if (sql == 'PRAGMA foreign_keys = ON') return null;
          if (sql.startsWith('BEGIN')) {
            expect(activeTransactionId, isNull, reason: 'no nested BEGIN');
            activeTransactionId = ++nextTransactionId;
            actions.add('begin');
            return {'transactionId': activeTransactionId};
          }
          expect(args?['transactionId'], activeTransactionId);
          expect(sql, anyOf('COMMIT', 'ROLLBACK'));
          actions.add(sql);
          activeTransactionId = null;
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          expect(sql, 'SELECT COUNT(*) FROM ledger_categories');
          expect(activeTransactionId, isNotNull);
          expect(args?['transactionId'], activeTransactionId);
          actions.add('count');
          return [{'count': catalog.categories.length}];
        case 'insert':
          expect(activeTransactionId, isNotNull);
          expect(args?['transactionId'], activeTransactionId);
          if (sql.startsWith('INSERT INTO ledger_categories')) {
            actions.add('seed');
          } else {
            expect(sql, startsWith('INSERT INTO ledger_entries'));
            actions.add('entry');
          }
          return 1;
        case 'update':
          expect(activeTransactionId, isNotNull);
          expect(args?['transactionId'], activeTransactionId);
          expect(sql, startsWith('UPDATE ledger_categories'));
          actions.add('seed-check');
          return 0;
        default:
          throw StateError('Unexpected database operation: ${call.method} $sql');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final db = await AppDatabase.instance.database;
    final seeds = [for (final _ in catalog.categories) ...['seed-check', 'seed']];
    await LedgerRepository(db).seedCategories(catalog);
    expect(actions, ['begin', ...seeds, 'COMMIT']);
    actions.clear();

    final abort = StateError('Caller rejected the operation');
    await expectLater(db.transaction((transaction) async {
      final ledger = LedgerRepository.inTransaction(transaction);
      await ledger.seedCategories(catalog);
      await ledger.insertEntry(LedgerEntry(
        id: 'sample-entry',
        observation: LedgerEntryObservation(
          amount: MinorUnitMoney(
            minorUnits: -1234,
            currencyCode: 'INR',
            currencyPrecision: 2,
          ),
          sourceDate: DateTime.utc(2026, 1, 1),
          sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
          provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
        ),
      ));
      expect(await ledger.categoryCount(), catalog.categories.length);
      throw abort;
    }), throwsA(same(abort)));

    expect(actions, ['begin', ...seeds, 'entry', 'count', 'ROLLBACK']);
    expect(openCount, 1);
  });
}
