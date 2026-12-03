import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/account_identity.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('metadata edits preserve identities and reject stale or unsafe changes', () async {
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final updates = <Map<Object?, Object?>>[];
    var changed = 1;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'update': updates.add(args!); return changed;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    final repo = LedgerRepository(await AppDatabase.instance.database);
    final account = Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR',
        alias: 'Before', institution: null, suffix: '0042');
    final card = PaymentInstrument(id: 'card', accountId: 'bank', kind: PaymentInstrumentKind.debitCard,
        alias: null, institution: 'Sample bank', suffix: '0123');
    await repo.updateAccountMetadata(expected: account, alias: 'After', institution: null, suffix: '0043');
    final accountSql = updates.last['sql'] as String;
    expect(accountSql, startsWith('UPDATE ledger_accounts SET'));
    expect(accountSql, contains('id = ?'));
    expect(accountSql, contains('type = ?'));
    expect(accountSql, contains('currency = ?'));
    expect(accountSql, contains('alias IS ? AND institution IS ? AND suffix IS ?'));
    expect(updates.last['arguments'], ['After', '0043', 'bank', 'bankSavings', 'INR', 'Before', null, '0042']);
    await repo.updateInstrumentMetadata(expected: card, alias: 'New card', institution: null, suffix: null);
    final cardSql = updates.last['sql'] as String;
    expect(cardSql, startsWith('UPDATE ledger_instruments SET'));
    expect(cardSql, contains('account_id = ?'));
    expect(cardSql, contains('kind = ?'));
    expect(cardSql, contains('alias IS ? AND institution IS ? AND suffix IS ?'));
    expect(updates.last['arguments'], ['New card', 'card', 'bank', 'debitCard', null, 'Sample bank', '0123']);
    final before = updates.length;
    await expectLater(repo.updateAccountMetadata(expected: account, alias: 'A1B2C3D4E5', institution: null, suffix: '0042'), throwsArgumentError);
    await expectLater(repo.updateInstrumentMetadata(expected: card, alias: null, institution: null, suffix: '123456'), throwsArgumentError);
    expect(updates, hasLength(before));
    changed = 0;
    await expectLater(repo.updateAccountMetadata(expected: account, alias: 'Stale', institution: null, suffix: '0042'), throwsStateError);
    await expectLater(repo.updateInstrumentMetadata(expected: card, alias: null, institution: null, suffix: '0123'), throwsStateError);
  });
}
