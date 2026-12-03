import 'package:expense_log_app/models/ledger_category_rule.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categories/mcc_category_map.dart';
import 'package:expense_log_app/modules/categorisation/expense_category_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('uses explicit correction, scoped and global approved rules in order', () async {
    final map = await MccCategoryMap.loadFromAsset(catalog: await BuiltInCategoryCatalog.loadFromAsset());
    final rules = [
      LedgerCategoryRule(key: 'sample merchant', accountId: null, categoryId: 'global', origin: LedgerCategoryRuleOrigin.userWritten),
      LedgerCategoryRule(key: 'sample merchant', accountId: 'account', categoryId: 'scoped', origin: LedgerCategoryRuleOrigin.userVerified),
    ];
    ExpenseCategoryResolution resolve({String? selected, String? account = 'account', LedgerEntryTreatment? treatment = LedgerEntryTreatment.expense}) =>
        resolveExpenseCategory(treatment: treatment, selectedCategoryId: selected, merchantKey: '  SAMPLE  MERCHANT ', accountId: account,
          approvedRules: rules, applicableBundledCategoryIds: ['bundled'], sourceMcc: TrustedSourceMcc('5411'), mccMap: map);
    expect(resolve(selected: 'chosen').categoryId, 'chosen');
    expect(resolve().categoryId, 'scoped');
    expect(resolve(account: null).categoryId, 'global');
    expect(resolve(treatment: LedgerEntryTreatment.transfer).categoryId, isNull);
  });

  test('ambiguity remains reviewable, trusted MCC resolves, suggestions never assign', () async {
    final map = await MccCategoryMap.loadFromAsset(catalog: await BuiltInCategoryCatalog.loadFromAsset());
    ExpenseCategoryResolution resolve({List<String> hits = const [], TrustedSourceMcc? mcc, String? proposal}) =>
        resolveExpenseCategory(treatment: LedgerEntryTreatment.expense, selectedCategoryId: null, merchantKey: null, accountId: null,
          approvedRules: const [], applicableBundledCategoryIds: hits, sourceMcc: mcc, mccMap: map, unverifiedSuggestionId: proposal);
    final conflict = resolve(hits: ['one', 'two'], mcc: TrustedSourceMcc('5411'));
    expect(conflict.source, ExpenseCategorySource.ambiguous);
    expect(conflict.needsReview, isTrue);
    expect(resolve(hits: ['one', 'one']).categoryId, 'one');
    expect(resolve(mcc: TrustedSourceMcc('5411')).source, ExpenseCategorySource.mcc);
    final suggestion = resolve(proposal: 'suggested');
    expect(suggestion.categoryId, isNull);
    expect(suggestion.proposalId, 'suggested');
    expect(suggestion.needsReview, isTrue);
    expect(resolve().source, ExpenseCategorySource.unresolved);
    expect(() => TrustedSourceMcc('not an MCC'), throwsArgumentError);
  });

  test('inadmissible observed keys skip approved rules and continue safely', () async {
    final map = await MccCategoryMap.loadFromAsset(catalog: await BuiltInCategoryCatalog.loadFromAsset());
    for (final key in ['x' * 257, 'Card 123456789', '   ']) {
      ExpenseCategoryResolution resolve({List<String> hits = const [], TrustedSourceMcc? mcc}) =>
          resolveExpenseCategory(treatment: LedgerEntryTreatment.expense, selectedCategoryId: null,
            merchantKey: key, accountId: null, approvedRules: const [],
            applicableBundledCategoryIds: hits, sourceMcc: mcc, mccMap: map);
      expect(resolve(hits: ['bundled']).source, ExpenseCategorySource.bundled);
      expect(resolve(mcc: TrustedSourceMcc('5411')).source, ExpenseCategorySource.mcc);
      final unresolved = resolve();
      expect(unresolved.source, ExpenseCategorySource.unresolved);
      expect(unresolved.categoryId, isNull);
      expect(unresolved.needsReview, isTrue);
    }
    expect(() => LedgerCategoryRule(key: 'x' * 257, accountId: null,
        categoryId: 'one', origin: LedgerCategoryRuleOrigin.userWritten), throwsArgumentError);
  });
}
