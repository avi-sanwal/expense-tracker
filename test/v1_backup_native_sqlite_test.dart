import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/core/db/v1_backup_restore.dart';
import 'package:expense_log_app/core/db/v1_backup_snapshot.dart';
import 'package:expense_log_app/models/account_identity.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_category_rule.dart';
import 'package:expense_log_app/models/v1_backup.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('native SQLite snapshot and atomic restore preserve supported ledger evidence', () async {
    final catalog = BuiltInCategoryCatalog.fromJsonString(
      File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
    );
    final builtIn = catalog.categories.first;
    Future<Database> open() async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
      await db.execute('PRAGMA foreign_keys = ON');
      await createLedgerSchema(db);
      await seedLedgerCategories(db, catalog);
      await db.execute('CREATE TABLE targets (id INTEGER PRIMARY KEY, monthly_limit REAL NOT NULL, yearly_limit REAL NOT NULL)');
      await db.execute('INSERT INTO targets VALUES (1, 100, 1000)');
      await db.execute('CREATE TABLE app_preferences (id INTEGER PRIMARY KEY, setup_completed INTEGER NOT NULL, assistance_choice TEXT, merchant_lookup_choice TEXT, merchant_share_choice TEXT, telemetry_endpoint TEXT)');
      await db.execute("INSERT INTO app_preferences VALUES (1, 1, 'onDevice', 'allow', 'allow', 'https://example.invalid')");
      await db.execute('CREATE TABLE analytics_queue (id INTEGER PRIMARY KEY)');
      return db;
    }

    final source = await open();
    final destination = await open();
    addTearDown(() async { await source.close(); await destination.close(); });
    final repository = LedgerRepository(source);
    await repository.insertAccount(Account(id: 'bank', type: AccountType.bankSavings, currency: 'INR', suffix: '1234'));
    await repository.insertAccount(Account(id: 'investment', type: AccountType.investment, currency: 'INR'));
    await repository.setCategoryReportingLabelOverride(id: builtIn.uuid, label: 'Personal');
    final privateId = await repository.createCustomCategory(name: 'Music lessons', primaryLabel: 'Family');
    await repository.setCategoryReportingLabelOverride(id: privateId, label: 'Activities');
    await repository.createCategoryRule(LedgerCategoryRule(
      key: 'Sample Shop', accountId: null, categoryId: privateId,
      origin: LedgerCategoryRuleOrigin.userWritten));
    await repository.createCategoryRule(LedgerCategoryRule(
      key: 'Sample Shop', accountId: 'bank', categoryId: builtIn.uuid,
      origin: LedgerCategoryRuleOrigin.userVerified));
    final amount = MinorUnitMoney(minorUnits: -9007199254740993, currencyCode: 'INR', currencyPrecision: 2);
    final date = DateTime.utc(2026, 2, 10);
    await repository.insertEntry(LedgerEntry(
      id: 'movement', userSelectedAccountId: 'bank', userSelectedTreatment: LedgerEntryTreatment.transfer,
      automaticCategoryId: builtIn.uuid, hasCategoryOverride: true,
      observation: LedgerEntryObservation(amount: amount, sourceDate: date,
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.statement,
          sourceReference: '123456789012', sourceReferenceKind: LedgerReferenceKind.impsRrn)),
    ));
    await repository.confirmSavingsCounterparty(entryId: 'movement', counterpartyAccountId: 'investment',
      expected: (accountId: 'bank', treatment: LedgerEntryTreatment.transfer, categoryId: null,
        needsReview: false, possibleDuplicate: false),
      expectedAmount: amount, expectedReportDate: date);
    final backup = await readV1BackupSnapshot(source);
    final oldCatalog = jsonDecode(backup.encode()) as Map<String, dynamic>;
    (oldCatalog['categories'] as List).firstWhere((row) => row['id'] == builtIn.uuid)['name'] = 'Previous catalog name';
    final privateRow = (oldCatalog['categories'] as List).firstWhere((row) => row['id'] == privateId);
    privateRow['name'] = '  Music lessons  ';
    privateRow['primary_label'] = '  Family  ';
    privateRow['reporting_label_override'] = '  Activities  ';
    for (final row in oldCatalog['category_rules'] as List) {
      row['key'] = '  SAMPLE   SHOP  ';
    }
    final olderNameBackup = await V1Backup.read(Stream.value(utf8.encode(jsonEncode(oldCatalog))));
    await replaceV1Backup(destination, olderNameBackup, catalog);
    final restored = LedgerRepository(destination);
    final entry = (await restored.entries()).single;
    expect(entry.observation.amount!.minorUnits, -9007199254740993);
    expect(entry.observation.provenance.sourceReference, '123456789012');
    expect(entry.observation.provenance.sourceReferenceKind, LedgerReferenceKind.impsRrn);
    expect(entry.automaticCategoryId, builtIn.uuid);
    expect(entry.hasCategoryOverride, isTrue);
    expect(entry.userSelectedCategoryId, isNull);
    expect(await restored.savingsCounterparties(), {'movement': 'investment'});
    final category = (await restored.categories()).singleWhere((item) => item.id == builtIn.uuid);
    expect(category.name, builtIn.primaryName);
    expect(category.reportingLabelOverride, 'Personal');
    final privateCategory = (await restored.categories()).singleWhere((item) => item.id == privateId);
    expect(privateCategory.name, 'Music lessons');
    expect(privateCategory.primaryLabel, 'Family');
    expect(privateCategory.reportingLabelOverride, 'Activities');
    final rules = await restored.categoryRules();
    expect(rules, hasLength(2));
    final global = rules.singleWhere((rule) => rule.accountId == null);
    final scoped = rules.singleWhere((rule) => rule.accountId == 'bank');
    expect(global.key, 'sample shop');
    expect(global.categoryId, privateId);
    expect(global.origin, LedgerCategoryRuleOrigin.userWritten);
    expect(scoped.key, 'sample shop');
    expect(scoped.categoryId, builtIn.uuid);
    expect(scoped.origin, LedgerCategoryRuleOrigin.userVerified);
    final preferences = (await destination.query('app_preferences')).single;
    expect(preferences['telemetry_endpoint'], isNull);
    expect(preferences['merchant_lookup_choice'], isNull);
    expect(preferences['merchant_share_choice'], isNull);
    expect(preferences['setup_completed'], 1);
    expect(preferences['assistance_choice'], 'onDevice');

    final invalid = jsonDecode(backup.encode()) as Map<String, dynamic>;
    (invalid['categories'] as List).firstWhere((row) => row['id'] == builtIn.uuid)['is_builtin'] = false;
    final invalidBackup = await V1Backup.read(Stream.value(utf8.encode(jsonEncode(invalid))));
    await expectLater(replaceV1Backup(destination, invalidBackup, catalog), throwsFormatException);
    expect((await restored.entries()).single.id, 'movement');

    await destination.update('targets', {'monthly_limit': 250.0, 'yearly_limit': 2500.0}, where: 'id = ?', whereArgs: [1]);
    await destination.update('app_preferences', {
      'telemetry_endpoint': 'https://example.invalid',
      'merchant_lookup_choice': 'allow',
      'merchant_share_choice': 'skip',
    }, where: 'id = ?', whereArgs: [1]);
    await destination.execute("CREATE TRIGGER reject_restore BEFORE INSERT ON ledger_entries BEGIN SELECT RAISE(ABORT, 'injected'); END");
    await expectLater(replaceV1Backup(destination, backup, catalog),
      throwsA(isA<DatabaseException>().having((error) => error.toString(), 'message', contains('injected'))));
    expect((await restored.entries()).single.id, 'movement');
    expect(await restored.savingsCounterparties(), {'movement': 'investment'});
    final rulesAfterFailure = await restored.categoryRules();
    expect(rulesAfterFailure, hasLength(2));
    expect(rulesAfterFailure.singleWhere((rule) => rule.accountId == null).categoryId, privateId);
    expect(rulesAfterFailure.singleWhere((rule) => rule.accountId == 'bank').categoryId, builtIn.uuid);
    final categoryAfterFailure = (await restored.categories()).singleWhere((item) => item.id == privateId);
    expect(categoryAfterFailure.name, 'Music lessons');
    expect(categoryAfterFailure.primaryLabel, 'Family');
    expect(categoryAfterFailure.reportingLabelOverride, 'Activities');
    final targets = await destination.query('targets');
    expect(targets.single['monthly_limit'], 250.0);
    final afterFailure = (await destination.query('app_preferences')).single;
    expect(afterFailure['telemetry_endpoint'], 'https://example.invalid');
    expect(afterFailure['merchant_lookup_choice'], 'allow');
    expect(afterFailure['merchant_share_choice'], 'skip');
    expect(afterFailure['setup_completed'], 1);
    expect(afterFailure['assistance_choice'], 'onDevice');
  });
}
