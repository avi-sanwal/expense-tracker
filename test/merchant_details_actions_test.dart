import 'dart:async';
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
import 'package:expense_log_app/modules/merchant/merchant_contribution_client.dart';
import 'package:expense_log_app/ui/widgets/merchant_transaction_controls.dart';
import 'package:expense_log_app/ui/local_suggestion_eligibility.dart';
import 'package:flutter/material.dart';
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
    int responseCode = 200,
    Future<void> Function()? beforeResponse,
    BuiltInCategoryCatalog? installedCategories,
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
        if (beforeResponse != null) await beforeResponse();
        if (responseCode == 404) return http.Response('', 404);
        return http.Response(jsonEncode({
          'categoryId': publicId, 'status': status.name, 'revision': 2,
        }), 200);
      }),
    );
    return MerchantDetailsActions(
      catalog: catalog, builtInCategories: installedCategories ?? categories, mccMap: mccMap,
      networkMerchantIds: admitted, lookup: live.lookup,
    );
  }

  Future<MerchantCategorySuggestion?> lookup(MerchantDetailsActions policy, {
    required LedgerEntry entry,
    MerchantChoice? choice = MerchantChoice.allow,
    List<LedgerCategoryRule> rules = const [],
    TrustedSourceMcc? sourceMcc,
  }) {
    final saved = _snapshot(entry, lookup: choice, rules: rules, sourceMcc: sourceMcc);
    return policy.lookupSuggestion(saved: saved, readCurrent: () async => saved);
  }

  test('neither consent nor registry membership alone admits a lookup', () async {
    final requests = <String>[];
    final denied = actions(requests, admitted: const {});
    expect(denied.canOfferLookup(_entry()), isFalse);
    expect(await lookup(denied, entry: _entry()), isNull);
    final approved = actions(requests);
    expect(approved.canOfferLookup(_entry()), isTrue);
    for (final choice in [null, MerchantChoice.skip]) {
      expect(await lookup(approved, entry: _entry(), choice: choice), isNull);
    }
    for (final entry in [
      _entry(label: 'Paid to Sample Shop'), _entry(needsReview: true),
      _entry(treatment: LedgerEntryTreatment.transfer), _entry(override: true),
      _entry(automaticCategoryId: publicId), _entry(possibleDuplicate: true),
    ]) {
      expect(await lookup(approved, entry: entry), isNull);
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
    final local = await lookup(approved, entry: _entry(), rules: [rule]);
    expect(local, isNull);
    expect(await lookup(approved, entry: _entry(), sourceMcc: TrustedSourceMcc(mcc)), isNull);
    expect(await lookup(actions(requests, verifiedCategory: publicId), entry: _entry()), isNull);
    expect(requests, isEmpty);
  });

  test('an explicit admitted lookup returns distinct accepted or verified evidence', () async {
    final requests = <String>[];
    for (final status in MerchantMappingStatus.values) {
      final accepted = await lookup(actions(requests, status: status), entry: _entry());
      expect(accepted, (categoryId: publicId, status: status, revision: 2));
    }
    expect(requests, [_digest, _digest]);
  });

  test('only an explicit saved public category can reach a sharing preview', () {
    final requests = <String>[];
    final approved = actions(requests);
    final corrected = _entry(categoryId: publicId, override: true);
    expect(approved.canOfferShare(corrected), isTrue);
    expect(approved.shareCandidate(entry: corrected, preferences: _preferences()), isNull);
    expect(approved.shareCandidate(entry: corrected,
      preferences: _preferences(lookup: MerchantChoice.allow, share: MerchantChoice.skip)), isNull);
    expect(approved.shareCandidate(entry: _entry(automaticCategoryId: publicId),
      preferences: _preferences(share: MerchantChoice.allow)), isNull);
    expect(approved.shareCandidate(entry: _entry(categoryId: 'private-category', override: true),
      preferences: _preferences(share: MerchantChoice.allow)), isNull);
    final candidate = approved.shareCandidate(
      entry: corrected, preferences: _preferences(lookup: MerchantChoice.skip, share: MerchantChoice.allow),
    );
    expect(candidate?.categoryId, publicId);
    expect(candidate?.merchant.digest, _digest);
    expect(actions(requests, admitted: const {}).canOfferShare(corrected), isFalse);
    expect(requests, isEmpty);
  });

  test('rechecks consent and exact saved entry after resolving local evidence', () async {
    final requests = <String>[];
    final policy = actions(requests);
    final saved = _snapshot(_entry(), lookup: MerchantChoice.allow);
    for (final current in [
      _snapshot(_entry(), lookup: MerchantChoice.skip, share: MerchantChoice.allow),
      _snapshot(_entry(possibleDuplicate: true), lookup: MerchantChoice.allow),
      _snapshot(_entry(label: 'Different shop'), lookup: MerchantChoice.allow),
    ]) {
      expect(await policy.lookupSuggestion(saved: saved, readCurrent: () async => current), isNull);
    }
    expect(requests, isEmpty);
  });

  test('suppresses an in-flight result after the saved expense or consent changes', () async {
    for (final current in [
      _snapshot(_entry(), lookup: MerchantChoice.skip, share: MerchantChoice.allow),
      _snapshot(_entry(possibleDuplicate: true), lookup: MerchantChoice.allow),
    ]) {
      final requests = <String>[];
      final dispatched = Completer<void>();
      final response = Completer<void>();
      final policy = actions(requests, beforeResponse: () {
        dispatched.complete();
        return response.future;
      });
      final saved = _snapshot(_entry(), lookup: MerchantChoice.allow);
      var latest = saved;
      final pending = policy.lookupSuggestion(saved: saved, readCurrent: () async => latest);
      await dispatched.future;
      latest = current;
      response.complete();
      expect(await pending, isNull);
      expect(requests, [_digest]);
    }
  });

  testWidgets('opening Details does not look up a merchant until the opted-in action', (tester) async {
    final requests = <String>[];
    final entry = _entry();
    MerchantChoice? choice;
    var reads = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MerchantTransactionControls(
      entry: entry, actions: actions(requests, status: MerchantMappingStatus.verified),
      categories: categories,
      readSaved: (forLookup) async {
        expect(forLookup, isTrue);
        reads++;
        return _snapshot(entry, lookup: choice, share: MerchantChoice.allow);
      },
    ))));
    expect(reads, 0);
    expect(requests, isEmpty);
    await tester.tap(find.text('Look up merchant category'));
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(requests, isEmpty);
    choice = MerchantChoice.allow;
    await tester.tap(find.text('Look up merchant category'));
    await tester.pumpAndSettle();
    expect(reads, 4);
    expect(requests, [_digest]);
    expect(find.textContaining('(verified merchant mapping)'), findsOneWidget);
  });

  testWidgets('Share rechecks the saved public correction before attestation', (tester) async {
    final requests = <String>[];
    final entry = _entry(categoryId: publicId, override: true);
    var current = entry;
    var shareChoice = MerchantChoice.skip;
    var requestsForToken = 0;
    final client = MerchantContributionClient(
      origin: Uri.parse('https://example.invalid'),
      categories: categories,
      requestToken: (_) async { requestsForToken++; return null; },
      createClient: () => throw StateError('Unexpected transport'),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MerchantTransactionControls(
      entry: entry, actions: actions(requests), categories: categories, contribution: client,
      readSaved: (forLookup) async {
        expect(forLookup, isFalse);
        return _snapshot(current, lookup: MerchantChoice.allow, share: shareChoice);
      },
    ))));
    await tester.tap(find.text('Preview merchant correction'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    shareChoice = MerchantChoice.allow;
    await tester.tap(find.text('Preview merchant correction'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(requestsForToken, 0);
    current = _entry(categoryId: 'private-category', override: true);
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.text('Sharing is unavailable. Check your choice in Settings.'), findsOneWidget);
    expect(requestsForToken, 0);
    expect(requests, isEmpty);
  });

  test('local proposal waits for a fresh explicit live miss only when eligible', () async {
    final requests = <String>[];
    final policy = actions(requests, responseCode: 404);
    final entry = _entry();
    var current = _snapshot(entry, lookup: MerchantChoice.allow);
    final offline = LocalSuggestionEligibility(entry: entry, readCurrent: () async => current,
      remoteConfigured: false, actions: () => null);
    expect(await offline.allowsSuggestion(), isTrue);
    expect(requests, isEmpty);
    final live = LocalSuggestionEligibility(entry: entry, readCurrent: () async => current,
      remoteConfigured: true, actions: () => policy);
    expect(await live.allowsSuggestion(), isFalse);
    expect(requests, isEmpty);
    final outcome = await policy.lookupOutcome(saved: current, readCurrent: () async => current);
    expect(outcome.status, MerchantDetailsLookupStatus.noUsableResult);
    live.recordOutcome(outcome);
    expect(await live.allowsSuggestion(), isTrue);
    expect(live.allowsSnapshot(_snapshot(entry, lookup: MerchantChoice.skip)), isFalse);
    expect(live.allowsSnapshot(_snapshot(entry, lookup: MerchantChoice.allow, rules: [
      LedgerCategoryRule(key: _label, accountId: null, categoryId: publicId,
        origin: LedgerCategoryRuleOrigin.userWritten),
    ])), isFalse);
    current = _snapshot(_entry(label: 'Different shop'), lookup: MerchantChoice.allow);
    expect(await live.allowsSuggestion(), isFalse);
    expect(requests, [_digest]);
  });

  testWidgets('an unavailable live category asks for local review and blocks the model', (tester) async {
    final rawCatalog = jsonDecode(File(BuiltInCategoryCatalog.assetPath).readAsStringSync())
        as Map<String, dynamic>;
    rawCatalog['categories'] = (rawCatalog['categories'] as List<dynamic>).skip(1).toList();
    final installedCategories = BuiltInCategoryCatalog.fromJsonString(jsonEncode(rawCatalog));
    final requests = <String>[];
    final entry = _entry();
    final saved = _snapshot(entry, lookup: MerchantChoice.allow);
    final policy = actions(requests, installedCategories: installedCategories);
    final result = await policy.lookupOutcome(saved: saved, readCurrent: () async => saved);
    expect(result.status, MerchantDetailsLookupStatus.unknownCategory);
    expect(result.suggestion, isNull);
    expect(requests, [_digest]);
    requests.clear();

    final outcomes = <MerchantDetailsLookupOutcome>[];
    final marking = Completer<bool>();
    var markCalls = 0;
    final modelGate = LocalSuggestionEligibility(entry: entry, readCurrent: () async => saved,
      remoteConfigured: true, actions: () => policy);
    modelGate.recordOutcome((status: MerchantDetailsLookupStatus.noUsableResult,
      suggestion: null, evidence: result.evidence));
    expect(await modelGate.allowsSuggestion(), isTrue);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MerchantTransactionControls(
      entry: entry, actions: policy, categories: installedCategories,
      readSaved: (forLookup) async => saved,
      markUnknownCategoryForReview: (evidence) {
        expect(evidence.matches(saved), isTrue);
        markCalls++;
        return marking.future;
      },
      onLookupOutcome: (outcome) { outcomes.add(outcome); modelGate.recordOutcome(outcome); },
    ))));
    expect(outcomes, isEmpty);
    await tester.tap(find.text('Look up merchant category'));
    for (var i = 0; i < 20 && markCalls == 0; i++) {
      await tester.pump();
    }
    expect(markCalls, 1);
    expect(outcomes.single.status, MerchantDetailsLookupStatus.unknownCategory);
    expect(await modelGate.allowsSuggestion(), isFalse);
    expect(find.textContaining('Review category:'), findsNothing);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(
      OutlinedButton, 'Look up merchant category')).onPressed, isNull);
    marking.complete(true);
    await tester.pumpAndSettle();
    expect(requests, [_digest]);
    expect(outcomes.single.status, MerchantDetailsLookupStatus.unknownCategory);
    expect(await modelGate.allowsSuggestion(), isFalse);
    final evidence = outcomes.single.evidence!;
    expect(evidence.matches(saved), isTrue);
    expect(evidence.matches(_snapshot(entry, lookup: MerchantChoice.skip)), isFalse);
    expect(evidence.matches(_snapshot(_entry(categoryId: 'private-category', override: true),
        lookup: MerchantChoice.allow)), isFalse);
    expect(sameLookupEvidence(_snapshot(entry), _snapshot(entry)), isTrue);
    final guidance = find.textContaining('Choose a category using the Category control above.');
    expect(guidance, findsOneWidget);
    final liveRegion = find.ancestor(of: guidance, matching: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.liveRegion == true,
    ));
    expect(liveRegion, findsOneWidget);
    expect(find.textContaining('Suggested category:'), findsNothing);
  });

  testWidgets('a stale lookup choice cannot mark an unknown category for review', (tester) async {
    final rawCatalog = jsonDecode(File(BuiltInCategoryCatalog.assetPath).readAsStringSync())
        as Map<String, dynamic>;
    rawCatalog['categories'] = (rawCatalog['categories'] as List<dynamic>).skip(1).toList();
    final installedCategories = BuiltInCategoryCatalog.fromJsonString(jsonEncode(rawCatalog));
    final requests = <String>[];
    final entry = _entry();
    final saved = _snapshot(entry, lookup: MerchantChoice.allow);
    final policy = actions(requests, installedCategories: installedCategories);
    final modelGate = LocalSuggestionEligibility(entry: entry, readCurrent: () async => saved,
      remoteConfigured: true, actions: () => policy);
    var durableReview = false;
    var markCalls = 0;
    final outcomes = <MerchantDetailsLookupOutcome>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MerchantTransactionControls(
      entry: entry, actions: policy,
      categories: installedCategories,
      readSaved: (_) async => saved,
      markUnknownCategoryForReview: (evidence) async {
        markCalls++;
        final current = _snapshot(entry, lookup: MerchantChoice.skip);
        if (!evidence.matches(current)) return false;
        durableReview = true;
        return true;
      },
      onLookupOutcome: (outcome) { outcomes.add(outcome); modelGate.recordOutcome(outcome); },
    ))));
    await tester.tap(find.text('Look up merchant category'));
    await tester.pumpAndSettle();
    expect(requests, [_digest]);
    expect(markCalls, 1);
    expect(durableReview, isFalse);
    expect(outcomes.single.status, MerchantDetailsLookupStatus.unknownCategory);
    expect(await modelGate.allowsSuggestion(), isFalse);
    expect(find.textContaining('Review category:'), findsNothing);
    expect(find.text('Could not mark this expense for category review. Reopen details and try again.'),
        findsOneWidget);
  });
}

AppPreferences _preferences({MerchantChoice? lookup, MerchantChoice? share}) => AppPreferences(
  setupCompleted: true, telemetryEnabled: false,
  merchantLookupChoice: lookup, merchantShareChoice: share,
);

MerchantTransactionSnapshot _snapshot(LedgerEntry entry, {
  MerchantChoice? lookup,
  MerchantChoice? share,
  List<LedgerCategoryRule> rules = const [],
  TrustedSourceMcc? sourceMcc,
}) => (entry: entry, approvedRules: rules, preferences: _preferences(lookup: lookup, share: share),
    sourceMcc: sourceMcc);

LedgerEntry _entry({
  String label = _label,
  LedgerEntryTreatment treatment = LedgerEntryTreatment.expense,
  bool needsReview = false,
  bool possibleDuplicate = false,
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
  possibleDuplicate: possibleDuplicate,
  hasCategoryOverride: override,
  userSelectedCategoryId: categoryId,
  automaticCategoryId: automaticCategoryId,
);
