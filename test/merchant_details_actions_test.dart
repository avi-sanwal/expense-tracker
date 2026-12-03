import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/models/ledger_category_rule.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categories/mcc_category_map.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/modules/categorisation/expense_category_resolver.dart';
import 'package:expense_log_app/modules/categorisation/merchant_live_lookup.dart';
import 'package:expense_log_app/modules/merchant/merchant_details_actions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _id = 'sample-shop';
const _label = 'Sample Shop';
const _digest = '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc';

void main() {
  final categories = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
  );
  final mccMap = MccCategoryMap.fromJsonString(
    File(MccCategoryMap.assetPath).readAsStringSync(), catalog: categories,
  );
  final publicId = categories.categories.first.uuid;
  const mcc = '5411';

  MerchantDetailsActions actions(List<String> requests, {
    Set<String> admitted = const {_id},
    String mode = 'single',
    String? verifiedCategory,
    MerchantMappingStatus status = MerchantMappingStatus.accepted,
  }) {
    final catalog = BundledMerchantCatalog.fromJsonStrings(
      registryJson: jsonEncode({
        'version': 1,
        'merchants': [{
          'id': _id, 'categoryMode': mode,
          'aliases': [{'name': _label, 'provenance': 'public fixture'}],
        }],
      }),
      verifiedMappingsJson: jsonEncode([
        if (verifiedCategory != null)
          {'merchantId': _id, 'scope': _id, 'digest': _digest,
            'categoryId': verifiedCategory, 'revision': 1},
      ]),
      categories: categories,
    );
    final live = MerchantLiveLookup(
      origin: Uri.parse('https://example.invalid'), categories: categories,
      createClient: () => MockClient((request) async {
        requests.add(request.body);
        return http.Response(jsonEncode({
          'categoryId': publicId, 'status': status.name, 'revision': 2,
        }), 200);
      }),
    );
    return MerchantDetailsActions(
      catalog: catalog, builtInCategories: categories, mccMap: mccMap,
      networkMerchantIds: admitted, lookup: live.lookup,
    );
  }

  test('neither consent nor registry membership alone admits a lookup', () async {
    final requests = <String>[];
    final denied = actions(requests, admitted: const {});
    expect(denied.canOfferLookup(_entry()), isFalse);
    expect(await denied.lookupSuggestion(
      entry: _entry(), choice: MerchantChoice.allow, approvedRules: const [],
    ), isNull);
    final approved = actions(requests);
    expect(approved.canOfferLookup(_entry()), isTrue);
    for (final choice in [null, MerchantChoice.skip]) {
      expect(await approved.lookupSuggestion(
        entry: _entry(), choice: choice, approvedRules: const [],
      ), isNull);
    }
    for (final entry in [
      _entry(label: 'Paid to Sample Shop'), _entry(needsReview: true),
      _entry(treatment: LedgerEntryTreatment.transfer), _entry(override: true),
      _entry(automaticCategoryId: publicId),
    ]) {
      expect(await approved.lookupSuggestion(
        entry: entry, choice: MerchantChoice.allow, approvedRules: const [],
      ), isNull);
    }
    expect(actions(requests, mode: 'multi').canOfferLookup(_entry()), isFalse);
    expect(requests, isEmpty);
  });

  test('trusted local evidence preempts live suggestions', () async {
    final requests = <String>[];
    final approved = actions(requests);
    final rule = LedgerCategoryRule(
      key: _label, accountId: null, categoryId: 'private-local-rule',
      origin: LedgerCategoryRuleOrigin.userWritten,
    );
    final local = await approved.lookupSuggestion(
      entry: _entry(), choice: MerchantChoice.allow, approvedRules: [rule],
    );
    expect(local, isNull);
    expect(await approved.lookupSuggestion(
      entry: _entry(), choice: MerchantChoice.allow, approvedRules: const [],
      sourceMcc: TrustedSourceMcc(mcc),
    ), isNull);
    expect(await actions(requests, verifiedCategory: publicId).lookupSuggestion(
      entry: _entry(), choice: MerchantChoice.allow, approvedRules: const [],
    ), isNull);
    expect(requests, isEmpty);
  });

  test('an explicit admitted lookup returns distinct accepted or verified evidence', () async {
    final requests = <String>[];
    for (final status in MerchantMappingStatus.values) {
      final accepted = await actions(requests, status: status).lookupSuggestion(
        entry: _entry(), choice: MerchantChoice.allow, approvedRules: const [],
      );
      expect(accepted, (categoryId: publicId, status: status));
    }
    expect(requests, [_digest, _digest]);
  });

  test('only an explicit saved public category can reach a sharing preview', () {
    final requests = <String>[];
    final approved = actions(requests);
    final corrected = _entry(categoryId: publicId, override: true);
    expect(approved.canOfferShare(corrected), isTrue);
    expect(approved.shareCandidate(entry: corrected, choice: null), isNull);
    expect(approved.shareCandidate(entry: corrected, choice: MerchantChoice.skip), isNull);
    expect(approved.shareCandidate(entry: _entry(automaticCategoryId: publicId),
      choice: MerchantChoice.allow), isNull);
    expect(approved.shareCandidate(entry: _entry(categoryId: 'private-category', override: true),
      choice: MerchantChoice.allow), isNull);
    final candidate = approved.shareCandidate(entry: corrected, choice: MerchantChoice.allow);
    expect(candidate?.categoryId, publicId);
    expect(candidate?.merchant.digest, _digest);
    expect(actions(requests, admitted: const {}).canOfferShare(corrected), isFalse);
    expect(requests, isEmpty);
  });
}

LedgerEntry _entry({
  String label = _label,
  LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
  bool needsReview = false,
  bool override = false,
  String? categoryId,
  String? automaticCategoryId,
}) => LedgerEntry(
  id: 'saved-expense',
  observation: LedgerEntryObservation(
    merchantLabel: label,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
  ),
  userSelectedTreatment: treatment,
  needsReview: needsReview,
  hasCategoryOverride: override,
  userSelectedCategoryId: categoryId,
  automaticCategoryId: automaticCategoryId,
);
