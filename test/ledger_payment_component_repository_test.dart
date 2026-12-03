import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

const _entryId = 'a2ec940d-2627-4951-9263-65035bd72a84';
final _observed = MinorUnitMoney(
  minorUnits: -1000, currencyCode: 'INR', currencyPrecision: 2,
);
final _confirmed = MinorUnitMoney(
  minorUnits: -1200, currencyCode: 'INR', currencyPrecision: 2,
);

LedgerPaymentComponent _component(LedgerPaymentComponentKind kind, int units) =>
    LedgerPaymentComponent(
      kind: kind,
      amount: MinorUnitMoney(
        minorUnits: units, currencyCode: 'INR', currencyPrecision: 2,
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('retains signed partial components against the confirmed amount', () async {
    final fixture = _PaymentDatabase();
    final db = await fixture.open();
    final repository = LedgerRepository(db);
    final principal = _component(LedgerPaymentComponentKind.principal, -1000);
    final fee = _component(LedgerPaymentComponentKind.fee, -75);

    expect(await repository.paymentSplitForEntry(_entryId), isNull);
    await repository.replacePaymentSplit(
      entryId: _entryId,
      expectedAmount: _confirmed,
      expectedComponents: const [],
      components: [fee, principal],
    );

    final reader = LedgerRepository(db);
    final split = (await reader.paymentSplitForEntry(_entryId))!;
    expect(split.observedAmount.minorUnits, -1200);
    expect(split.knownAmountMinorUnits, BigInt.from(-1075));
    expect(split.unresolvedAmountMinorUnits, BigInt.from(-125));
    expect({
      for (final component in split.components)
        component.kind: (
          component.amount.minorUnits,
          component.amount.currencyCode,
          component.amount.currencyPrecision,
        ),
    }, {
      LedgerPaymentComponentKind.principal: (-1000, 'INR', 2),
      LedgerPaymentComponentKind.fee: (-75, 'INR', 2),
    });
    final saved = (await reader.entries()).single;
    expect(saved.observation.amount?.minorUnits, -1000);
    expect(saved.confirmedAmount?.minorUnits, -1200);
  });

  test('rejects stale or invalid replacement before any writes', () async {
    final fixture = _PaymentDatabase();
    final repository = LedgerRepository(await fixture.open());
    final principal = _component(LedgerPaymentComponentKind.principal, -1000);
    final fee = _component(LedgerPaymentComponentKind.fee, -75);
    await repository.replacePaymentSplit(
      entryId: _entryId,
      expectedAmount: _confirmed,
      expectedComponents: const [],
      components: [principal, fee],
    );
    final writes = fixture.writes.length;

    await expectLater(repository.replacePaymentSplit(
      entryId: _entryId,
      expectedAmount: _observed,
      expectedComponents: [fee, principal],
      components: const [],
    ), throwsStateError);
    await expectLater(repository.replacePaymentSplit(
      entryId: _entryId,
      expectedAmount: _confirmed,
      expectedComponents: [principal],
      components: const [],
    ), throwsStateError);
    await expectLater(repository.replacePaymentSplit(
      entryId: _entryId,
      expectedAmount: _confirmed,
      expectedComponents: [fee, principal],
      components: [_component(LedgerPaymentComponentKind.interest, -1201)],
    ), throwsArgumentError);

    expect(fixture.writes, hasLength(writes));
    final split = (await repository.paymentSplitForEntry(_entryId))!;
    expect(split.knownAmountMinorUnits, BigInt.from(-1075));
    expect(split.components, hasLength(2));
  });
}

class _PaymentDatabase {
  final _components = <Map<String, Object?>>[];
  final writes = <String>[];
  int? _transaction;
  int _nextTransaction = 0;

  Future<Database> open() async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, _handle);
    final db = await openDatabase('/sample/payment-test.db');
    addTearDown(() async {
      await db.close();
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    return db;
  }

  Future<Object?> _handle(MethodCall call) async {
    final args = call.arguments as Map<Object?, Object?>;
    final sql = args['sql'] as String? ?? '';
    final values = args['arguments'] as List? ?? const [];
    switch (call.method) {
      case 'openDatabase':
        return {'id': 1};
      case 'closeDatabase':
        return null;
      case 'execute':
        if (sql.startsWith('BEGIN')) {
          expect(_transaction, isNull);
          return {'transactionId': _transaction = ++_nextTransaction};
        }
        expect(sql, anyOf('COMMIT', 'ROLLBACK'));
        _transaction = null;
        return null;
      case 'query':
        if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
        if (sql.contains('FROM ledger_entries')) {
          return [{
            'id': _entryId, 'source': 'manual',
            'minor_units': -1000, 'currency_code': 'INR', 'currency_precision': 2,
            'confirmed_amount_minor_units': -1200,
            'confirmed_currency_code': 'INR', 'confirmed_currency_precision': 2,
          }];
        }
        if (sql.contains('FROM ledger_payment_components')) {
          expect(values, [_entryId]);
          return _components.map(Map<String, Object?>.of).toList();
        }
        if (sql.contains('FROM ledger_refund_links')) return <Map<String, Object?>>[];
      case 'update':
        if (sql.startsWith('DELETE FROM ledger_payment_components')) {
          _recordWrite(sql, args);
          expect(values, [_entryId]);
          final count = _components.length;
          _components.clear();
          return count;
        }
      case 'insert':
        if (sql.contains('INTO ledger_payment_components')) {
          _recordWrite(sql, args);
          final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!
              .split(',').map((column) => column.trim()).toList();
          _components.add({
            for (var index = 0; index < columns.length; index++)
              columns[index]: values[index],
          });
          return 1;
        }
    }
    throw StateError('Unexpected database operation: ${call.method} $sql');
  }

  void _recordWrite(String sql, Map<Object?, Object?> args) {
    expect(_transaction, isNotNull);
    expect(args['transactionId'], _transaction);
    writes.add(sql);
  }
}
