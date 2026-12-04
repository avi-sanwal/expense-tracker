import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('automatic, explicit category and explicit Uncategorized remain distinct in reports', () {
    LedgerEntry entry(String id, {String? selected, bool? overridden}) => LedgerEntry(
      id: id, automaticCategoryId: 'auto', userSelectedCategoryId: selected,
      hasCategoryOverride: overridden, userSelectedTreatment: LedgerEntryTreatment.expense,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(minorUnits: -100, currencyCode: 'INR', currencyPrecision: 2),
        sourceDate: DateTime.utc(2026, 1, 1),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );
    final automatic = entry('auto');
    final selected = entry('selected', selected: 'chosen');
    final none = entry('none', overridden: true);
    expect(automatic.effectiveCategoryId, 'auto');
    expect(selected.effectiveCategoryId, 'chosen');
    expect(none.effectiveCategoryId, isNull);
    final totals = LedgerSpendingReport.forPeriod([automatic, selected, none],
        startDate: DateTime.utc(2026, 1, 1), endDateExclusive: DateTime.utc(2026, 2, 1))
        .expensesByCurrency.values.single;
    expect(totals.categoryTotals, {'auto': BigInt.from(100), 'chosen': BigInt.from(100), null: BigInt.from(100)});
  });

  test('automatic and explicit overrides persist and reject stale updates', () async {
    final fixture = _CategoryDatabase();
    final repository = LedgerRepository(await fixture.open());
    await repository.setAutomaticCategory(entryId: 'entry', expectedCategoryId: null, categoryId: 'auto');
    await repository.setCategoryOverride(entryId: 'entry', expectedOverride: false,
        expectedCategoryId: null, enabled: true, categoryId: null);
    var entry = (await repository.entries()).single;
    expect(entry.automaticCategoryId, 'auto');
    expect(entry.hasCategoryOverride, isTrue);
    expect(entry.effectiveCategoryId, isNull);
    await expectLater(repository.setCategoryOverride(entryId: 'entry', expectedOverride: false,
        expectedCategoryId: null, enabled: true, categoryId: 'chosen'), throwsStateError);
    await repository.setCategoryOverride(entryId: 'entry', expectedOverride: true,
        expectedCategoryId: null, enabled: false, categoryId: null);
    entry = (await LedgerRepository(await fixture.openAgain()).entries()).single;
    expect(entry.effectiveCategoryId, 'auto');
    await expectLater(repository.setAutomaticCategory(entryId: 'entry', expectedCategoryId: null,
        categoryId: 'other'), throwsStateError);
  });

  test('selection update guards null category override and can reset it atomically', () async {
    final fixture = _CategoryDatabase();
    final repository = LedgerRepository(await fixture.open());
    const selection = (accountId: null, treatment: LedgerEntryTreatment.expense,
      categoryId: null, needsReview: false, possibleDuplicate: false);
    await expectLater(repository.updateSelections(id: 'entry', expected: selection, updated: selection,
        expectedCategoryOverride: false), throwsArgumentError);
    await repository.updateSelections(id: 'entry', expected: selection, updated: selection,
        expectedCategoryOverride: false, updatedCategoryOverride: true);
    expect((await repository.entries()).single.hasCategoryOverride, isTrue);
    await expectLater(repository.updateSelections(id: 'entry', expected: selection, updated: selection,
        expectedCategoryOverride: false, updatedCategoryOverride: false), throwsStateError);
    await repository.updateSelections(id: 'entry', expected: selection, updated: selection,
        expectedCategoryOverride: true, updatedCategoryOverride: false);
    expect((await repository.entries()).single.hasCategoryOverride, isFalse);
  });

  test('suggestion acceptance rejects stale automatic category and treatment', () async {
    final fixture = _CategoryDatabase();
    final repository = LedgerRepository(await fixture.open());
    const expected = (accountId: null, treatment: LedgerEntryTreatment.expense,
      categoryId: null, needsReview: false, possibleDuplicate: false);
    const updated = (accountId: null, treatment: LedgerEntryTreatment.expense,
      categoryId: 'suggested', needsReview: false, possibleDuplicate: false);
    Future<void> apply(String? automatic) => repository.updateSelections(
      id: 'entry', expected: expected, updated: updated,
      expectedCategoryOverride: false, updatedCategoryOverride: true,
      expectedAutomaticCategory: (categoryId: automatic));

    fixture.row['automatic_category_id'] = 'new automatic';
    await expectLater(apply(null), throwsStateError);
    expect(fixture.row['category_override'], 0);
    await expectLater(apply('old automatic'), throwsStateError);
    fixture.row['selected_treatment'] = 'income';
    await expectLater(apply('new automatic'), throwsStateError);
    fixture.row['selected_treatment'] = 'expense';
    fixture.row['category_override'] = 1;
    await expectLater(apply('new automatic'), throwsStateError);
    fixture.row['category_override'] = 0;
    await apply('new automatic');
    expect(fixture.row['selected_category_id'], 'suggested');
    expect(fixture.row['automatic_category_id'], 'new automatic');
    expect(fixture.row['category_override'], 1);
    fixture.row['selected_category_id'] = null;
    fixture.row['category_override'] = 0;
    fixture.row['automatic_category_id'] = null;
    await apply(null);
    expect(fixture.row['selected_category_id'], 'suggested');
  });

  test('category review survives unrelated saves and requires a current explicit resolution', () async {
    final fixture = _CategoryDatabase();
    final repository = LedgerRepository(await fixture.open());
    const selection = (accountId: null, treatment: LedgerEntryTreatment.expense,
      categoryId: null, needsReview: false, possibleDuplicate: false);
    await repository.markCategoryNeedsReview('entry');
    await repository.markCategoryNeedsReview('entry');
    expect((await LedgerRepository(await fixture.openAgain()).entries()).single.categoryNeedsReview, isTrue);
    await repository.updateSelections(id: 'entry', expected: selection, updated: selection);
    expect((await repository.entries()).single.categoryNeedsReview, isTrue);
    await expectLater(repository.updateSelections(id: 'entry', expected: selection, updated: selection,
      resolveCategoryReview: true), throwsArgumentError);
    await expectLater(repository.updateSelections(id: 'entry', expected: selection, updated: selection,
      expectedCategoryNeedsReview: false, resolveCategoryReview: true), throwsStateError);
    await repository.updateSelections(id: 'entry', expected: selection, updated: selection,
      expectedCategoryNeedsReview: true, resolveCategoryReview: true,
      expectedCategoryOverride: false, updatedCategoryOverride: true);
    final entry = (await repository.entries()).single;
    expect(entry.categoryNeedsReview, isFalse);
    expect(entry.hasCategoryOverride, isTrue);
    expect(entry.effectiveCategoryId, isNull);
  });

  test('changing away from expense clears category review', () async {
    final fixture = _CategoryDatabase();
    final repository = LedgerRepository(await fixture.open());
    const before = (accountId: null, treatment: LedgerEntryTreatment.expense,
      categoryId: null, needsReview: false, possibleDuplicate: false);
    const after = (accountId: null, treatment: LedgerEntryTreatment.income,
      categoryId: null, needsReview: false, possibleDuplicate: false);
    await repository.markCategoryNeedsReview('entry');
    await repository.updateSelections(id: 'entry', expected: before, updated: after);
    expect((await repository.entries()).single.categoryNeedsReview, isFalse);
    await expectLater(repository.markCategoryNeedsReview('entry'), throwsStateError);
  });
}

class _CategoryDatabase {
  late Database db;
  final row = <String, Object?>{
    'id': 'entry', 'source': 'manual', 'selected_treatment': 'expense',
    'category_override': 0, 'category_needs_review': 0, 'needs_review': 0, 'possible_duplicate': 0,
  };
  Future<Database> openAgain() async => db;
  Future<Database> open() async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previous = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'openDatabase': return {'id': 1};
        case 'closeDatabase': return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_entries')) return [Map<String, Object?>.of(row)];
        case 'update':
          if (sql.startsWith('UPDATE ledger_entries')) {
            final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            final changes = <String, Object?>{};
            var index = 0;
            for (final assignment in assignments) {
              final parts = assignment.split('=');
              changes[parts.first.trim()] = parts.last.trim() == '?' ? values[index++] : null;
            }
            if (values[index++] != row['id']) return 0;
            if (sql.contains('selected_account_id IS NULL')) {
              if (row['selected_account_id'] != null || row['selected_treatment'] != values[index++]) return 0;
              if (row['selected_category_id'] != null || row['needs_review'] != values[index++] ||
                  row['possible_duplicate'] != values[index++]) return 0;
              if (sql.contains('AND category_override = ?') && row['category_override'] != values[index++]) return 0;
              if (sql.contains('AND category_needs_review = ?') && row['category_needs_review'] != values[index++]) return 0;
              if (sql.contains('AND automatic_category_id IS NULL') && row['automatic_category_id'] != null) return 0;
              if (sql.contains('AND automatic_category_id = ?') && row['automatic_category_id'] != values[index++]) return 0;
            } else if (sql.contains("selected_treatment = 'expense'")) {
              if (row['selected_treatment'] != 'expense') return 0;
              if (sql.contains('category_override = 0')) {
                if (row['category_override'] != 0) return 0;
                row.addAll(changes);
                return 1;
              }
              final old = sql.contains('automatic_category_id IS NULL') ? null : values[index++];
              if (row['automatic_category_id'] != old) return 0;
            } else {
              if (row['category_override'] != values[index++]) return 0;
              final old = sql.contains('selected_category_id IS NULL') ? null : values[index++];
              if (row['selected_category_id'] != old) return 0;
            }
            row.addAll(changes);
            return 1;
          }
      }
      throw StateError('Unexpected database operation: ${call.method} $sql');
    });
    db = await openDatabase('/sample/category-decision.db');
    addTearDown(() async { await db.close(); messenger.setMockMethodCallHandler(channel, null); databaseFactory = previous; });
    return db;
  }
}
