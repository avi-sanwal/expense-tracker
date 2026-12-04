import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/models/ledger_category_rule.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categories/mcc_category_map.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/modules/categorisation/expense_category_orchestrator.dart';
import 'package:expense_log_app/modules/categorisation/expense_category_resolver.dart';
import 'package:expense_log_app/modules/categorisation/merchant_live_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _merchant = 'Sample Shop';
const _digest = '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc';
const _unknown = '11111111-1111-4111-8111-111111111111';

void main() {
  final categories = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
  );
  final categoryId = categories.categories.first.uuid;
  final mccMap = MccCategoryMap.fromJsonString(
    File(MccCategoryMap.assetPath).readAsStringSync(), catalog: categories,
  );
  const mcc = '5411';

  BundledMerchantCatalog catalog({String mode = 'single', String? mapping}) =>
      BundledMerchantCatalog.fromJsonStrings(
        registryJson: jsonEncode({
          'version': 1,
          'merchants': [{
            'id': 'sample-shop',
            'categoryMode': mode,
            'aliases': [{'name': _merchant, 'provenance': 'public fixture'}],
          }],
        }),
        verifiedMappingsJson: jsonEncode([
          if (mapping != null)
            {'merchantId': 'sample-shop', 'scope': 'sample-shop', 'digest': _digest,
              'categoryId': mapping, 'revision': 4},
        ]),
        categories: categories,
      );

  MerchantLiveLookup fakeLookup(List<String> requests, {int code = 200, String status = 'accepted',
    String? mappedCategory}) => MerchantLiveLookup(
    origin: Uri.parse('https://example.invalid'),
    categories: categories,
    createClient: () => MockClient((request) async {
      requests.add(request.body);
      return http.Response(jsonEncode({
        'categoryId': mappedCategory ?? categoryId, 'status': status, 'revision': 7,
      }), code);
    }),
  );

  test('correction, exact user rule, bundled category and MCC never start lookup', () async {
    final requests = <String>[];
    final lookup = fakeLookup(requests);
    final mapped = catalog(mapping: categoryId);
    final unmapped = catalog();
    final rule = LedgerCategoryRule(key: _merchant, accountId: 'account',
      categoryId: 'private-local-rule', origin: LedgerCategoryRuleOrigin.userWritten);
    final mccCategory = mccMap.categoryUuidFor(mcc)!;
    final correction = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
      selectedCategoryId: 'private-correction', accountId: 'account', approvedRules: [rule],
      merchantCatalog: mapped, sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect((correction.categoryId, correction.localSource),
        ('private-correction', ExpenseCategorySource.correction));
    final approved = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense, merchantKey: _merchant, accountId: 'account',
      approvedRules: [rule], merchantCatalog: mapped,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect((approved.categoryId, approved.localSource),
        ('private-local-rule', ExpenseCategorySource.scopedRule));
    final bundled = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
      merchantCatalog: mapped, sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect((bundled.categoryId, bundled.localSource), (categoryId, ExpenseCategorySource.bundled));
    final trusted = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
      merchantCatalog: unmapped, sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect((trusted.categoryId, trusted.localSource), (mccCategory, ExpenseCategorySource.mcc));
    expect(requests, isEmpty);
  });

  test('unknown verified data, conflicting local aliases and non-expenses never use live', () async {
    final requests = <String>[];
    final lookup = fakeLookup(requests);
    final unknown = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
      merchantCatalog: catalog(mapping: _unknown),
      savedProposalId: 'local-proposal',
      mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect(unknown.categoryId, isNull);
    expect(unknown.proposalId, 'local-proposal');
    expect(unknown.reviewReason, ExpenseCategoryReviewReason.unknownVerifiedCategory);
    final ambiguous = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
      merchantCatalog: catalog(mapping: categoryId), applicableBundledCategoryIds: const ['other-bundle'],
      sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect(ambiguous.categoryId, isNull);
    expect(ambiguous.localSource, ExpenseCategorySource.ambiguous);
    expect(ambiguous.reviewReason, ExpenseCategoryReviewReason.ambiguousLocalEvidence);
    for (final treatment in [null, LedgerEntryTreatment.transfer, LedgerEntryTreatment.refund]) {
      final nonExpense = await resolveExpenseCategoryWithMerchant(
        treatment: treatment, merchantKey: _merchant, selectedCategoryId: 'old-category',
        merchantCatalog: catalog(mapping: categoryId), savedProposalId: 'old-proposal',
        lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
      );
      expect(nonExpense.categoryId, isNull);
      expect(nonExpense.proposalId, isNull);
      expect(nonExpense.needsReview, isFalse);
    }
    expect(requests, isEmpty);
  });

  test('missing MCC map keeps local results and prevents an otherwise eligible lookup', () async {
    final requests = <String>[];
    final lookup = fakeLookup(requests);
    for (final code in [null, TrustedSourceMcc(mcc)]) {
      final unresolved = await resolveExpenseCategoryWithMerchant(
        treatment: LedgerEntryTreatment.expense,
        merchantKey: _merchant,
        merchantCatalog: catalog(),
        sourceMcc: code,
        lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
      );
      expect(unresolved.categoryId, isNull);
      expect(unresolved.needsReview, isTrue);
    }
    final local = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense,
      merchantKey: _merchant,
      merchantCatalog: catalog(mapping: categoryId),
      sourceMcc: TrustedSourceMcc(mcc),
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect(local.categoryId, categoryId);
    expect(local.needsReview, isFalse);
    expect(requests, isEmpty);
  });

  test('unknown verified UUID keeps applicable bundled category in Review', () async {
    final requests = <String>[];
    final lookup = fakeLookup(requests);
    final result = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense,
      merchantKey: _merchant,
      merchantCatalog: catalog(mapping: _unknown),
      applicableBundledCategoryIds: [categoryId],
      sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect(result.categoryId, categoryId);
    expect(result.localSource, ExpenseCategorySource.bundled);
    expect(result.reviewReason, ExpenseCategoryReviewReason.unknownVerifiedCategory);
    expect(requests, isEmpty);
  });

  test('unknown verified UUID keeps trusted MCC in Review unless explicitly resolved', () async {
    final requests = <String>[];
    final lookup = fakeLookup(requests);
    final merchantCatalog = catalog(mapping: _unknown);
    final result = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense,
      merchantKey: _merchant, merchantCatalog: merchantCatalog,
      sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect(result.categoryId, mccMap.categoryUuidFor(mcc));
    expect(result.localSource, ExpenseCategorySource.mcc);
    expect(result.reviewReason, ExpenseCategoryReviewReason.unknownVerifiedCategory);
    final explicit = await resolveExpenseCategoryWithMerchant(
      treatment: LedgerEntryTreatment.expense,
      merchantKey: _merchant, merchantCatalog: merchantCatalog,
      selectedCategoryId: 'explicit-category',
      sourceMcc: TrustedSourceMcc(mcc), mccMap: mccMap,
      lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
    );
    expect(explicit.categoryId, 'explicit-category');
    expect(explicit.needsReview, isFalse);
    expect(requests, isEmpty);
  });

  test('allowed known single merchants use accepted or verified results before a saved proposal', () async {
    final requests = <String>[];
    for (final mappingStatus in MerchantMappingStatus.values) {
      final lookup = fakeLookup(requests, status: mappingStatus.name);
      final result = await resolveExpenseCategoryWithMerchant(
        treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
        merchantCatalog: catalog(), savedProposalId: 'local-proposal', mccMap: mccMap,
        lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
      );
      expect(result.categoryId, categoryId);
      expect(result.liveStatus, mappingStatus);
      expect(result.proposalId, isNull);
      expect(result.needsReview, isFalse);
    }
    expect(requests, [_digest, _digest]);
  });

  test('miss permits a saved proposal; unknown live category requires review', () async {
    final requests = <String>[];
    for (final status in [404, 200]) {
      final lookup = fakeLookup(requests, code: status, mappedCategory: _unknown);
      final result = await resolveExpenseCategoryWithMerchant(
        treatment: LedgerEntryTreatment.expense, merchantKey: _merchant,
        merchantCatalog: catalog(), savedProposalId: 'local-proposal', mccMap: mccMap,
        lookupOptedIn: true, lookupAllowed: true, lookup: lookup.lookup,
      );
      expect(result.categoryId, isNull);
      expect(result.proposalId, status == 404 ? 'local-proposal' : null);
      expect(result.reviewReason, status == 404
          ? ExpenseCategoryReviewReason.savedProposal
          : ExpenseCategoryReviewReason.unknownLiveCategory);
    }
    expect(requests, [_digest, _digest]);
  });

  test('missing consent, denied context, unknown alias and multi mode never call lookup', () async {
    final requests = <String>[];
    final lookup = fakeLookup(requests);
    for (final (optedIn, allowed, alias, mode) in [
      (false, true, _merchant, 'single'),
      (true, false, _merchant, 'single'),
      (true, true, 'Unknown shop', 'single'),
      (true, true, _merchant, 'multi'),
    ]) {
      final result = await resolveExpenseCategoryWithMerchant(
        treatment: LedgerEntryTreatment.expense, merchantKey: alias,
        merchantCatalog: catalog(mode: mode), mccMap: mccMap,
        lookupOptedIn: optedIn, lookupAllowed: allowed, lookup: lookup.lookup,
      );
      expect(result.categoryId, isNull);
      expect(result.reviewReason, ExpenseCategoryReviewReason.unresolved);
    }
    expect(requests, isEmpty);
  });
}
