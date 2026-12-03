import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('writes and reads bound observations and user choices', () async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    final writes = <Map<Object?, Object?>>[];
    final storedRows = <Map<String, Object?>>[];
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) return storedRows;
          throw StateError('Unexpected query: $sql');
        case 'execute':
          return null;
        case 'insert':
          writes.add(args!);
          final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!
              .group(1)!.split(',').map((column) => column.trim()).toList();
          final values = args['arguments'] as List;
          final placeholders = RegExp(r'VALUES\s*\(([^)]+)\)', caseSensitive: false)
              .firstMatch(sql)!.group(1)!.split(',');
          var argumentIndex = 0;
          final row = <String, Object?>{};
          for (var i = 0; i < columns.length; i++) {
            final placeholder = placeholders[i].trim();
            if (placeholder == '?') {
              row[columns[i]] = values[argumentIndex++];
            } else if (placeholder.toUpperCase() == 'NULL') {
              row[columns[i]] = null;
            } else {
              throw StateError('Unexpected insert value: $placeholder');
            }
          }
          storedRows.add(row);
          return 1;
        default:
          throw StateError('Unexpected operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final repository = LedgerRepository(await AppDatabase.instance.database);
    final localInstant = DateTime.utc(2025, 12, 31, 19);
    await repository.insertEntry(LedgerEntry(
      id: 'entry',
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(
          minorUnits: -1234,
          currencyCode: 'INR',
          currencyPrecision: 2,
        ),
        sourceDate: localInstant,
        sourceDatePrecision: LedgerEntryDatePrecision.instant,
        sourceCivilDate: DateTime.utc(2026, 1, 1),
        provenance: const LedgerEntryProvenance(
          source: LedgerEntrySource.statement,
          sourceReference: '987654321012345',
        ),
      ),
      userSelectedAccountId: 'account',
      userSelectedTreatment: LedgerEntryTreatment.expense,
    ));
    expect(writes.single['sql'], contains('INSERT INTO ledger_entries'));
    expect(writes.single['arguments'], containsAll([
      'entry', -1234, 'INR', 2, 'instant', 'statement', 'account', 'expense',
      localInstant.toUtc().toIso8601String(), '987654321012345',
    ]));
    final saved = (await repository.entries()).single;
    expect(saved.observation.provenance.sourceReference, '987654321012345');
    expect(saved.observation.sourceDate, localInstant.toUtc());
    expect(saved.observation.sourceCivilDate, DateTime(2026, 1, 1));
    expect(writes.first['arguments'], contains('2026-01-01'));

    await repository.insertEntry(LedgerEntry(
      id: 'calendar',
      needsReview: true,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(
          minorUnits: 1,
          currencyCode: 'INR',
          currencyPrecision: 2,
        ),
        sourceDate: DateTime.utc(2026, 1, 2, 23, 30),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    ));
    expect(writes.last['arguments'], contains('2026-01-02'));
    expect((await repository.entries()).last.observation.sourceDate,
        DateTime(2026, 1, 2));
    expect((await repository.entries()).last.needsReview, isTrue);
    expect((await repository.entries()).last.possibleDuplicate, isFalse);

    final capture = DateTime(2026, 1, 3, 12);
    await repository.insertEntry(LedgerEntry(
      id: 'capture-only',
      observation: LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
        capturedAt: capture,
        merchantLabel: 'Sample Store',
      ),
      needsReview: true,
      possibleDuplicate: true,
    ));
    final captured = (await repository.entries()).last;
    expect(captured.observation.amount, isNull);
    expect(captured.observation.sourceDate, isNull);
    expect(captured.observation.sourceDatePrecision, isNull);
    expect(captured.observation.capturedAt, capture.toUtc());
    expect(captured.observation.merchantLabel, 'Sample Store');
    expect(captured.needsReview, isTrue);
    expect(captured.possibleDuplicate, isTrue);
    expect(writes.last['arguments'], contains(capture.toUtc().toIso8601String()));
    await repository.insertEntry(LedgerEntry(
      id: 'imps',
      observation: LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(
          source: LedgerEntrySource.statement,
          sourceReference: '123456789012',
          sourceReferenceKind: LedgerReferenceKind.impsRrn,
        ),
      ),
    ));
    final imps = (await repository.entries()).last.observation.provenance;
    expect(imps.sourceReference, '123456789012');
    expect(imps.sourceReferenceKind, LedgerReferenceKind.impsRrn);
    await repository.insertEntry(LedgerEntry(
      id: 'corrected',
      observation: LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
      confirmedAmount: MinorUnitMoney(minorUnits: -2451, currencyCode: 'INR', currencyPrecision: 2),
      confirmedReportDate: DateTime.utc(2026, 1, 15, 23),
    ));
    final corrected = (await repository.entries()).last;
    expect(corrected.observation.amount, isNull);
    expect(corrected.observation.sourceDate, isNull);
    expect(corrected.confirmedAmount!.minorUnits, -2451);
    expect(corrected.confirmedReportDate, DateTime(2026, 1, 15));
    await expectLater(repository.insertEntry(LedgerEntry(
      id: 'bad-reference',
      observation: LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(
          source: LedgerEntrySource.statement,
          sourceReference: '123456789012\n',
          sourceReferenceKind: LedgerReferenceKind.impsRrn,
        ),
      ),
    )), throwsArgumentError);
    await expectLater(repository.insertEntry(LedgerEntry(
      id: 'unsafe',
      observation: LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
        merchantLabel: 'Account 123456789',
      ),
    )), throwsArgumentError);

    for (final label in ['Account １２３４５６', 'Account 1234\u00a05678', 'Account 1234..--5678']) {
      await expectLater(repository.insertEntry(LedgerEntry(
        id: 'unsafe-variant',
        observation: LedgerEntryObservation(
          provenance: const LedgerEntryProvenance(source: LedgerEntrySource.notification),
          merchantLabel: label,
        ),
      )), throwsArgumentError);
    }

    await expectLater(
      repository.insertAccount(Account(
        id: 'bad',
        type: AccountType.wallet,
        currency: 'INR',
        alias: 'Account 123456789',
      )),
      throwsArgumentError,
    );
    for (final number in [
      '1234\u20135678\u20139012\u20133456',
      '1234\u20225678\u20229012\u20223456',
      '1234,5678', '1234:5678', '(1234)5678', '1234a5678',
      '\u0661\u0662\u0663\u0664,\u0665\u0666\u0667\u0668',
    ]) {
      await expectLater(repository.insertAccount(Account(
        id: 'unsafe-account', type: AccountType.bankSavings, currency: 'INR', alias: number,
      )), throwsArgumentError);
      await expectLater(repository.insertAccount(Account(
        id: 'unsafe-institution', type: AccountType.bankSavings, currency: 'INR', institution: number,
      )), throwsArgumentError);
      await expectLater(repository.insertInstrument(PaymentInstrument(
        id: 'unsafe-card', accountId: 'account', kind: PaymentInstrumentKind.debitCard, alias: number,
      )), throwsArgumentError);
      await expectLater(repository.insertInstrument(PaymentInstrument(
        id: 'unsafe-card-institution', accountId: 'account', kind: PaymentInstrumentKind.debitCard, institution: number,
      )), throwsArgumentError);
    }
    expect(writes, hasLength(5));
  });
}
