import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../core/calendar_date.dart';
import '../core/privacy/metadata.dart';
import 'account_identity.dart';
import 'ledger_category_rule.dart';
import 'ledger_entry.dart';
import 'ledger_payment_split.dart';

typedef BackupCategory = ({String id, String name, String primaryLabel,
  String? reportingLabelOverride, bool isBuiltIn});
typedef BackupDuplicate = ({String candidateId, String originalId, String? decision});
typedef BackupTransfer = ({String outgoingId, String incomingId});
typedef BackupRefund = ({String refundId, String expenseId, String? componentKind});

/// A validated local backup; it does not read or modify device storage.
final class V1Backup {
  V1Backup._(this._data, this.monthlyTarget, this.yearlyTarget, this.categoryRules,
      this.categories, this.accounts, this.instruments,
      this.entries, this.duplicates, this.transfers, this.refunds, this.splits,
      this.savingsCounterparties);

  static const maxBytes = 32 * 1024 * 1024;
  final String _data;
  final double monthlyTarget;
  final double yearlyTarget;
  final List<LedgerCategoryRule> categoryRules;
  final List<BackupCategory> categories;
  final List<Account> accounts;
  final List<PaymentInstrument> instruments;
  final List<LedgerEntry> entries;
  final List<BackupDuplicate> duplicates;
  final List<BackupTransfer> transfers;
  final List<BackupRefund> refunds;
  final Map<String, LedgerPaymentSplit> splits;
  final Map<String, String> savingsCounterparties;

  static Future<V1Backup> read(Stream<List<int>> chunks) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      if (chunk.length > maxBytes - buffer.length) {
        throw const FormatException('Backup exceeds size limit.');
      }
      buffer.add(chunk);
    }
    final bytes = TransferableTypedData.fromList([buffer.takeBytes()]);
    return Isolate.run(() => _decodeBytes(bytes));
  }

  static V1Backup _decodeBytes(TransferableTypedData bytes) {
    final input = bytes.materialize().asUint8List();
    _checkJsonComplexity(input);
    final Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(input));
    } on FormatException {
      throw const FormatException('Invalid backup JSON or UTF-8.');
    }
    try {
      return _decode(parsed);
    } on FormatException {
      rethrow;
    } on ArgumentError {
      throw const FormatException('Invalid backup value.');
    } on StateError {
      throw const FormatException('Invalid backup value.');
    } on TypeError {
      throw const FormatException('Invalid backup value.');
    }
  }

  String encode() => _data;

  static V1Backup _decode(Object? input) {
    final root = _object(input, {
      'format', 'version', 'targets', 'categories', 'accounts', 'instruments',
      'entries', 'duplicate_reviews', 'transfers', 'payment_components',
      'refund_links', 'category_rules',
    });
    if (root['format'] != 'expense-log-v1' || root['version'] is! int || root['version'] != 1) _invalid();
    final targets = _object(root['targets'], {'monthly', 'yearly'});
    for (final target in targets.values) {
      if (target is! num || !target.isFinite || target <= 0) _invalid();
    }

    final categories = <BackupCategory>[];
    final categoryIds = <String>{};
    for (final value in _list(root['categories'])) {
      final row = _object(value, {'id', 'name', 'primary_label', 'reporting_label_override', 'is_builtin'});
      final id = _id(row['id']);
      if (!RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$').hasMatch(id) ||
          !categoryIds.add(id)) _invalid();
      categories.add((id: id, name: _categoryText(row['name']),
        primaryLabel: _categoryText(row['primary_label']),
        reportingLabelOverride: row['reporting_label_override'] == null ? null : _categoryText(row['reporting_label_override']),
        isBuiltIn: _bool(row['is_builtin'])));
    }
    final accounts = <Account>[];
    final accountIds = <String>{};
    for (final value in _list(root['accounts'])) {
      final row = _object(value, {'id', 'type', 'currency', 'institution', 'alias', 'suffix'});
      final id = _accountEntityId(row['id']);
      if (!accountIds.add(id)) _invalid();
      final currency = _string(row['currency']);
      if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency)) _invalid();
      accounts.add(Account(id: id, type: AccountType.values.byName(_string(row['type'])),
        currency: currency, institution: _accountText(row['institution']),
        alias: _accountText(row['alias']), suffix: _nullableString(row['suffix'])));
    }
    final instruments = <PaymentInstrument>[];
    final instrumentIds = <String>{};
    for (final value in _list(root['instruments'])) {
      final row = _object(value, {'id', 'account_id', 'kind', 'institution', 'alias', 'suffix'});
      final id = _accountEntityId(row['id']);
      final accountId = _id(row['account_id']);
      if (!instrumentIds.add(id) || !accountIds.contains(accountId)) _invalid();
      instruments.add(PaymentInstrument(id: id, accountId: accountId,
        kind: PaymentInstrumentKind.values.byName(_string(row['kind'])),
        institution: _accountText(row['institution']), alias: _accountText(row['alias']),
        suffix: _nullableString(row['suffix'])));
    }

    final entries = <LedgerEntry>[];
    final entriesById = <String, LedgerEntry>{};
    final savingsCounterparties = <String, String>{};
    for (final value in _list(root['entries'])) {
      final row = _object(value, {'id', 'amount', 'source_date', 'source_date_precision',
        'source_civil_date', 'source', 'source_reference', 'source_reference_kind',
        'captured_at', 'merchant_label', 'selected_account_id', 'selected_treatment',
        'selected_category_id', 'automatic_category_id', 'category_override', 'category_needs_review',
        'confirmed_savings_counterparty_id', 'needs_review', 'possible_duplicate', 'confirmed_amount',
        'confirmed_report_date'});
      final id = _id(row['id']);
      if (entriesById.containsKey(id)) _invalid();
      final account = _nullableString(row['selected_account_id']);
      final category = _nullableString(row['selected_category_id']);
      final automaticCategory = _nullableString(row['automatic_category_id']);
      final override = _bool(row['category_override']);
      final categoryNeedsReview = _bool(row['category_needs_review']);
      final counterparty = _nullableString(row['confirmed_savings_counterparty_id']);
      if ((account != null && !accountIds.contains(account)) ||
          (category != null && !categoryIds.contains(category)) ||
          (automaticCategory != null && !categoryIds.contains(automaticCategory)) ||
          (!override && category != null) ||
          (counterparty != null && !accountIds.contains(counterparty))) _invalid();
      if (counterparty != null) savingsCounterparties[id] = counterparty;
      final source = LedgerEntrySource.values.byName(_string(row['source']));
      final reference = _nullableString(row['source_reference']);
      final kindName = _nullableString(row['source_reference_kind']);
      final kind = kindName == null ? null : LedgerReferenceKind.values.byName(kindName);
      // The live reader must omit untyped source references; only verified IMPS evidence is portable.
      if ((reference == null) != (kind == null) || (kind != null &&
          (kind != LedgerReferenceKind.impsRrn || source != LedgerEntrySource.statement ||
           !RegExp(r'^[0-9]{12}$').hasMatch(reference!)))) _invalid();
      final precisionName = _nullableString(row['source_date_precision']);
      final precision = precisionName == null ? null : LedgerEntryDatePrecision.values.byName(precisionName);
      final sourceDate = precision == LedgerEntryDatePrecision.calendarDate
          ? _date(row['source_date']) : _instant(row['source_date']);
      final treatment = _nullableString(row['selected_treatment']);
      if (categoryNeedsReview && (override || treatment != 'expense')) _invalid();
      final entry = LedgerEntry(id: id,
        observation: LedgerEntryObservation(amount: _money(row['amount']), sourceDate: sourceDate,
          sourceDatePrecision: precision, sourceCivilDate: _date(row['source_civil_date']),
          capturedAt: _instant(row['captured_at']), merchantLabel: _metadata(row['merchant_label']),
          provenance: LedgerEntryProvenance(source: source, sourceReference: reference, sourceReferenceKind: kind)),
        userSelectedAccountId: account, userSelectedCategoryId: category,
        automaticCategoryId: automaticCategory, hasCategoryOverride: override,
        categoryNeedsReview: categoryNeedsReview,
        userSelectedTreatment: treatment == null ? null : LedgerEntryTreatment.values.byName(treatment),
        needsReview: _bool(row['needs_review']), possibleDuplicate: _bool(row['possible_duplicate']),
        confirmedAmount: _money(row['confirmed_amount']), confirmedReportDate: _date(row['confirmed_report_date']));
      entries.add(entry);
      entriesById[id] = entry;
    }

    final duplicates = <BackupDuplicate>[];
    final duplicateIds = <String>{};
    for (final value in _list(root['duplicate_reviews'])) {
      final row = _object(value, {'candidate_id', 'original_id', 'decision'});
      final candidate = _id(row['candidate_id']);
      final original = _id(row['original_id']);
      final decision = _nullableString(row['decision']);
      if (!entriesById.containsKey(candidate) || !entriesById.containsKey(original) ||
          candidate == original || !duplicateIds.add(candidate) ||
          (decision != null && !{'duplicate', 'keepBoth'}.contains(decision))) _invalid();
      duplicates.add((candidateId: candidate, originalId: original, decision: decision));
    }
    final transfers = <BackupTransfer>[];
    final linkedEntries = <String>{};
    for (final value in _list(root['transfers'])) {
      final row = _object(value, {'outgoing_id', 'incoming_id'});
      final outgoing = _id(row['outgoing_id']);
      final incoming = _id(row['incoming_id']);
      if (!entriesById.containsKey(outgoing) || !entriesById.containsKey(incoming) ||
          outgoing == incoming || !linkedEntries.add(outgoing) || !linkedEntries.add(incoming)) _invalid();
      transfers.add((outgoingId: outgoing, incomingId: incoming));
    }
    final accountsById = {for (final account in accounts) account.id: account};
    final decisions = {for (final duplicate in duplicates) duplicate.candidateId: duplicate.decision};
    for (final evidence in savingsCounterparties.entries) {
      final entry = entriesById[evidence.key]!;
      final source = accountsById[entry.userSelectedAccountId];
      final destination = accountsById[evidence.value];
      final amount = entry.confirmedAmount ?? entry.observation.amount;
      final duplicate = decisions.containsKey(entry.id)
          ? decisions[entry.id] != 'keepBoth' : entry.possibleDuplicate;
      bool isSavings(Account account) => account.type == AccountType.fixedDeposit ||
          account.type == AccountType.investment;
      if (source == null || destination == null || source.id == destination.id ||
          entry.userSelectedTreatment != LedgerEntryTreatment.transfer || entry.needsReview ||
          (entry.confirmedReportDate == null && entry.observation.sourceDate == null) ||
          amount == null || amount.minorUnits == 0 || duplicate || linkedEntries.contains(entry.id) ||
          source.currency != amount.currencyCode || destination.currency != amount.currencyCode ||
          isSavings(source) == isSavings(destination)) _invalid();
    }
    final refunds = <BackupRefund>[];
    final refundIds = <String>{};
    for (final value in _list(root['refund_links'])) {
      final row = _object(value, {'refund_id', 'expense_id', 'component_kind'});
      final refund = _id(row['refund_id']);
      final expense = _id(row['expense_id']);
      final kind = _nullableString(row['component_kind']);
      if (!entriesById.containsKey(refund) || !entriesById.containsKey(expense) || refund == expense ||
          !refundIds.add(refund) || (kind != null && !{'interest', 'fee'}.contains(kind))) _invalid();
      refunds.add((refundId: refund, expenseId: expense, componentKind: kind));
    }
    final componentGroups = <String, List<LedgerPaymentComponent>>{};
    for (final value in _list(root['payment_components'])) {
      final row = _object(value, {'entry_id', 'kind', 'minor_units'});
      final id = _id(row['entry_id']);
      final entry = entriesById[id];
      final amount = entry?.confirmedAmount ?? entry?.observation.amount;
      if (amount == null) _invalid();
      (componentGroups[id] ??= []).add(LedgerPaymentComponent(
        kind: LedgerPaymentComponentKind.values.byName(_string(row['kind'])),
        amount: MinorUnitMoney(minorUnits: _minorUnits(row['minor_units']),
          currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision)));
    }
    final splits = <String, LedgerPaymentSplit>{};
    for (final group in componentGroups.entries) {
      final entry = entriesById[group.key]!;
      splits[group.key] = LedgerPaymentSplit(
        observedAmount: (entry.confirmedAmount ?? entry.observation.amount)!, components: group.value);
    }
    final rules = <LedgerCategoryRule>[];
    final ruleSlots = <(String, String?)>{};
    for (final value in _list(root['category_rules'])) {
      final row = _object(value, {'key', 'account_id', 'category_id', 'origin'});
      final account = _nullableString(row['account_id']);
      final category = _id(row['category_id']);
      if ((account != null && !accountIds.contains(account)) || !categoryIds.contains(category)) _invalid();
      final key = _string(row['key']);
      if (_containsPaymentIdentifier(key)) _invalid();
      final rule = LedgerCategoryRule(key: key, accountId: account, categoryId: category,
        origin: LedgerCategoryRuleOrigin.values.byName(_string(row['origin'])));
      if (!ruleSlots.add((rule.key, account))) _invalid();
      rules.add(rule);
    }
    return V1Backup._(jsonEncode(root), (targets['monthly'] as num).toDouble(),
      (targets['yearly'] as num).toDouble(), List.unmodifiable(rules),
      List.unmodifiable(categories), List.unmodifiable(accounts),
      List.unmodifiable(instruments), List.unmodifiable(entries), List.unmodifiable(duplicates),
      List.unmodifiable(transfers), List.unmodifiable(refunds), Map.unmodifiable(splits),
      Map.unmodifiable(savingsCounterparties));
  }
}

void _checkJsonComplexity(Uint8List input) {
  const maxDepth = 32;
  const maxSeparators = 4000000;
  var depth = 0;
  var separators = 0;
  var quoted = false;
  var escaped = false;
  for (final byte in input) {
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (byte == 0x5c) {
        escaped = true;
      } else if (byte == 0x22) {
        quoted = false;
      }
    } else if (byte == 0x22) {
      quoted = true;
    } else if (byte == 0x5b || byte == 0x7b) {
      if (++depth > maxDepth) {
        throw const FormatException('Backup JSON exceeds complexity limit.');
      }
    } else if (byte == 0x5d || byte == 0x7d) {
      if (depth > 0) depth--;
    } else if (byte == 0x2c || byte == 0x3a) {
      if (++separators > maxSeparators) {
        throw const FormatException('Backup JSON exceeds complexity limit.');
      }
    }
  }
}

Never _invalid() => throw const FormatException('Invalid v1 backup.');

Map<String, dynamic> _object(Object? value, Set<String> keys) {
  if (value is! Map<String, dynamic> || value.length != keys.length ||
      !value.keys.every(keys.contains)) _invalid();
  return value;
}

List<dynamic> _list(Object? value) { if (value is! List) _invalid(); return value; }
String _string(Object? value) { if (value is! String || value.isEmpty || value.length > 4096) _invalid(); return value; }
String _id(Object? value) {
  final id = _string(value);
  if (id.length > 128 || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) _invalid();
  return id;
}
String _accountEntityId(Object? value) {
  final id = _id(value);
  final uuid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$');
  if (!uuid.hasMatch(id) && containsTooManyAccountDigits(id)) _invalid();
  return id;
}
String? _nullableString(Object? value) => value == null ? null : _string(value);
bool _bool(Object? value) { if (value is! bool) _invalid(); return value; }
String _categoryText(Object? value) {
  final text = _string(value);
  if (text.trim().isEmpty || containsExternalNumberInCategoryText(text)) _invalid();
  return text;
}
String? _accountText(Object? value) {
  final text = _nullableString(value);
  if (text != null && (containsTooManyAccountDigits(text) || _containsPaymentIdentifier(text))) _invalid();
  return text;
}
String? _metadata(Object? value) {
  final text = _nullableString(value);
  if (text != null && (containsExternalNumber(text) || _containsPaymentIdentifier(text))) _invalid();
  return text;
}
bool _containsPaymentIdentifier(String text) =>
    RegExp(r'[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+').hasMatch(text);
int _minorUnits(Object? value) {
  final text = _string(value);
  if (!RegExp(r'^(?:0|-[1-9][0-9]*|[1-9][0-9]*)$').hasMatch(text) || text.length > 20) _invalid();
  final number = BigInt.parse(text);
  if (number < BigInt.parse('-9223372036854775808') || number > BigInt.parse('9223372036854775807')) _invalid();
  return number.toInt();
}
MinorUnitMoney? _money(Object? value) {
  if (value == null) return null;
  final row = _object(value, {'minor_units', 'currency_code', 'currency_precision'});
  if (row['currency_precision'] is! int) _invalid();
  return MinorUnitMoney(minorUnits: _minorUnits(row['minor_units']),
    currencyCode: _string(row['currency_code']), currencyPrecision: row['currency_precision'] as int);
}
DateTime? _date(Object? value) {
  if (value == null) return null;
  final text = _string(value);
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text) || !hasValidIsoCalendarDate(text)) _invalid();
  return DateTime.parse(text);
}
DateTime? _instant(Object? value) {
  if (value == null) return null;
  final text = _string(value);
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,6})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$').hasMatch(text) ||
      !hasValidIsoCalendarDate(text)) _invalid();
  final date = DateTime.tryParse(text);
  if (date == null) _invalid();
  return date;
}
