import 'dart:io';
import 'package:expense_log_app/models/ledger_category_rule.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categorisation/local_category_proposal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final catalog = BuiltInCategoryCatalog.fromJsonString(File(BuiltInCategoryCatalog.assetPath).readAsStringSync());
  LedgerEntry entry({LedgerEntryTreatment? treatment = LedgerEntryTreatment.expense, bool review = false, bool duplicate = false, bool categoryOverride = false, String? automaticCategoryId}) => LedgerEntry(
    id: 'entry', userSelectedTreatment: treatment, needsReview: review,
    possibleDuplicate: duplicate,
    hasCategoryOverride: categoryOverride, automaticCategoryId: automaticCategoryId,
    observation: LedgerEntryObservation(merchantLabel: 'Sample Books',
      provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual)),
  );
  test('returns only an allowed local category as an uncommitted suggestion', () async {
    var calls = 0;
    final result = await suggestLocalCategory(entry: entry(), catalog: catalog, approvedRules: const [],
      generate: (prompt, {required schema, required maxTokens}) async {
        calls++;
        expect(prompt, contains('Sample Books'));
        expect(maxTokens, 64);
        return '{"category":"c0"}';
      });
    expect(result, (status: LocalCategoryProposalStatus.suggested, categoryId: catalog.categories.first.uuid));
    expect(calls, 1);
    expect(await suggestLocalCategory(entry: entry(), catalog: catalog, approvedRules: const [],
      generate: (prompt, {required schema, required maxTokens}) async => '{"category":"none"}'), (status: LocalCategoryProposalStatus.abstained, categoryId: null));
  });
  test('rejects invalid and non-allowlisted replies', () async {
    for (final reply in ['{}', '{"category":"c99999"}', '{"category":"c0","extra":1}', 'not json']) {
      await expectLater(suggestLocalCategory(entry: entry(), catalog: catalog, approvedRules: const [],
        generate: (prompt, {required schema, required maxTokens}) async => reply), throwsFormatException);
    }
  });
  test('malformed and oversized replies do not appear in errors', () async {
    const marker = 'private-sample-marker';
    for (final reply in ['{ $marker', '${'x' * 4096}$marker']) {
      try {
        await suggestLocalCategory(entry: entry(), catalog: catalog, approvedRules: const [],
          generate: (prompt, {required schema, required maxTokens}) async => reply);
        fail('Expected an invalid suggestion error');
      } on FormatException catch (error) {
        expect(error.toString(), isNot(contains(marker)));
        expect(error.source, isNull);
      }
    }
  });
  test('does not run for non-expenses, reviewed items or approved matching rules', () async {
    var calls = 0;
    Future<String> generate(String prompt, {required Map<String, Object?> schema, required int maxTokens}) async {
      calls++;
      return '{"category":"c0"}';
    }
    for (final item in [entry(treatment: LedgerEntryTreatment.transfer), entry(review: true), entry(duplicate: true), entry(categoryOverride: true), entry(automaticCategoryId: catalog.categories.first.uuid)]) {
      await expectLater(suggestLocalCategory(entry: item, catalog: catalog, approvedRules: const [], generate: generate), throwsStateError);
    }
    expect(await suggestLocalCategory(entry: entry(), catalog: catalog,
      approvedRules: [LedgerCategoryRule(key: 'sample books', accountId: null,
        categoryId: catalog.categories.first.uuid, origin: LedgerCategoryRuleOrigin.userWritten)],
      generate: generate), (status: LocalCategoryProposalStatus.localEvidence, categoryId: null));
    expect(calls, 0);
  });
}
