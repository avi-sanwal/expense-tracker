import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../models/account_identity.dart';
import '../../models/inr_paise_parser.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_category_rule.dart';
import '../../models/ledger_payment_split.dart';
import '../../modules/categories/built_in_category_catalog.dart';
import '../../modules/ai_advisor/offline_model_service.dart';
import '../../modules/categorisation/expense_category_orchestrator.dart';
import '../../modules/categorisation/bundled_merchant_catalog.dart';
import '../../modules/categorisation/local_category_proposal.dart';
import '../../modules/reports/ledger_spending_report.dart' show ledgerReportingDay;
import '../format_ledger_money.dart';
import '../screens/categories_screen.dart';
import 'category_picker.dart';
import 'payment_breakdown_dialog.dart';

class _CategorySelection {
  const _CategorySelection(this.id, {this.created = false});
  final String? id;
  final bool created;
}
class _SavingsConfirmationExists implements Exception {}
class TransactionDetailsResult {
  const TransactionDetailsResult({
    this.deletedEntry,
    this.message = 'Transaction saved.',
  });
  final DeletedLedgerEntry? deletedEntry;
  final String message;
}

Future<TransactionDetailsResult?> showTransactionDetailsSheet(
  BuildContext context,
  LedgerEntry transaction, {
  ({TransferLink link, LedgerEntry otherEntry, String otherAccountLabel})?
      matchedTransfer,
  LedgerPaymentSplit? paymentSplit,
  BundledMerchantCatalog? merchantCatalog,
  bool Function()? categoryReviewIsMarked,
  OfflineModelService? offlineModel,
  Future<bool> Function()? allowOnDeviceSuggestion,
  Future<bool> Function(Transaction)? allowOnDeviceSuggestionInTransaction,
  Widget Function(BuiltInCategoryCatalog categories, bool blocked)? merchantControls,
}) => showModalBottomSheet<TransactionDetailsResult>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  isDismissible: false,
  enableDrag: false,
  builder: (_) => _TransactionDetailsSheet(
    transaction: transaction,
    matchedTransfer: matchedTransfer,
    paymentSplit: paymentSplit,
    merchantCatalog: merchantCatalog,
    categoryReviewIsMarked: categoryReviewIsMarked,
    offlineModel: offlineModel,
    allowOnDeviceSuggestion: allowOnDeviceSuggestion,
    allowOnDeviceSuggestionInTransaction: allowOnDeviceSuggestionInTransaction,
    merchantControls: merchantControls,
  ),
);

class _TransactionDetailsSheet extends StatefulWidget {
  const _TransactionDetailsSheet({
    required this.transaction,
    this.matchedTransfer,
    this.paymentSplit,
    this.merchantCatalog,
    this.categoryReviewIsMarked,
    this.offlineModel,
    this.allowOnDeviceSuggestion,
    this.allowOnDeviceSuggestionInTransaction,
    this.merchantControls,
  });
  final LedgerEntry transaction;
  final ({TransferLink link, LedgerEntry otherEntry, String otherAccountLabel})?
      matchedTransfer;
  final LedgerPaymentSplit? paymentSplit;
  final BundledMerchantCatalog? merchantCatalog;
  final bool Function()? categoryReviewIsMarked;
  final OfflineModelService? offlineModel;
  final Future<bool> Function()? allowOnDeviceSuggestion;
  final Future<bool> Function(Transaction)? allowOnDeviceSuggestionInTransaction;
  final Widget Function(BuiltInCategoryCatalog categories, bool blocked)? merchantControls;

  @override
  State<_TransactionDetailsSheet> createState() => _TransactionDetailsSheetState();
}

enum _AmountDirection { outgoing, incoming }

class _TransactionDetailsSheetState extends State<_TransactionDetailsSheet> {
  OfflineModelService get _offlineModel => widget.offlineModel ?? OfflineModelService.instance;
  late String? _accountId = widget.transaction.userSelectedAccountId;
  late String? _categoryId = widget.transaction.userSelectedCategoryId;
  late bool _categoryOverride = widget.transaction.hasCategoryOverride;
  late LedgerEntryTreatment? _treatment = widget.transaction.userSelectedTreatment;
  late DateTime? _reportDate = widget.transaction.confirmedReportDate;
  String? _enteredAmount;
  _AmountDirection? _selectedTransferDirection;
  List<Account> _accounts = [];
  List<LedgerCategory> _categories = [];
  BuiltInCategoryCatalog? _catalog;
  ({RefundLink link, LedgerEntry expense})? _linkedRefund;
  String? _savingsCounterpartyId;
  String get _savingsCounterpartyName {
    for (final account in _accounts) {
      if (account.id == _savingsCounterpartyId) {
        return account.alias ?? account.institution ?? account.type.name;
      }
    }
    return 'Account unavailable';
  }
  bool _loading = true;
  bool _loadFailed = false;
  bool _busy = false;
  bool _appliedLocalSuggestion = false;
  bool _explicitCategoryChoice = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.matchedTransfer == null) {
      _loadChoices();
    } else {
      _loading = false;
    }
  }

  Future<void> _loadChoices() async {
    try {
      final database = await AppDatabase.instance.database;
      final repository = LedgerRepository(database);
      final accounts = await repository.accounts();
      final categories = await repository.categories();
      final catalog = await BuiltInCategoryCatalog.loadFromAsset();
      final savingsCounterparties = widget.transaction.userSelectedTreatment == LedgerEntryTreatment.transfer
          ? await repository.savingsCounterparties() : <String, String>{};
      final linkedRefund = widget.transaction.userSelectedTreatment == LedgerEntryTreatment.refund
          ? await database.transaction((transaction) async {
              final reader = LedgerRepository.inTransaction(transaction);
              for (final link in await reader.refundLinks()) {
                if (link.refundEntryId != widget.transaction.id) continue;
                final expenses = await reader.entries(ids: {link.expenseEntryId});
                if (expenses.isEmpty) throw StateError('Refund target disappeared.');
                return (link: link, expense: expenses.single);
              }
              return null;
            })
          : null;
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _savingsCounterpartyId = savingsCounterparties[widget.transaction.id];
        _categories = categories;
        _catalog = catalog;
        _linkedRefund = linkedRefund;
        _loading = false;
      });
    } on Exception {
      _showChoicesLoadFailure();
    } on StateError {
      _showChoicesLoadFailure();
    }
  }

  Future<void> _changeSavingsCounterparty() async {
    if (_busy || _loading || _loadFailed) return;
    if (_hasPendingChanges) {
      setState(() => _error = 'Save or discard transaction changes before changing the savings confirmation.');
      return;
    }
    final current = _savingsCounterpartyId;
    if (current != null) {
      final clear = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Clear savings confirmation?'),
          content: const Text('Clear this confirmation before linking a matching transfer. Review the entry again.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear confirmation')),
          ],
        ),
      );
      if (clear != true || !mounted) return;
      setState(() { _busy = true; _error = null; });
      try {
        final repository = LedgerRepository(await AppDatabase.instance.database);
        await repository.clearSavingsCounterparty(entryId: widget.transaction.id,
            expectedCounterpartyAccountId: current);
        if (mounted) Navigator.pop(context, const TransactionDetailsResult(message: 'Savings confirmation cleared. Review the entry before linking a transfer.'));
      } on StateError {
        if (mounted) setState(() => _error = 'Savings confirmation changed. Reopen transaction details.');
      } on DatabaseException {
        AppLogger.error('TransactionDetails', 'Could not clear savings confirmation');
        if (mounted) setState(() => _error = 'Could not clear savings confirmation. Try again.');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    final amount = _existingAmount;
    final date = widget.transaction.confirmedReportDate ?? _observedReportDay;
    final sourceId = widget.transaction.userSelectedAccountId;
    final sources = _accounts.where((account) => account.id == sourceId).toList();
    if (widget.transaction.userSelectedTreatment != LedgerEntryTreatment.transfer ||
        widget.transaction.needsReview || amount == null || amount.minorUnits == 0 ||
        date == null || sources.length != 1) {
      setState(() => _error = 'Save a reviewed transfer with an account, amount and date first.');
      return;
    }
    bool isSavings(Account account) => account.type == AccountType.fixedDeposit || account.type == AccountType.investment;
    final source = sources.single;
    final choices = _accounts.where((account) => account.id != source.id &&
        account.currency == amount.currencyCode && source.currency == amount.currencyCode &&
        isSavings(account) != isSavings(source)).toList();
    if (choices.isEmpty) {
      setState(() => _error = 'No eligible other account is available. Add a matching account in Settings.');
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirm other account'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Choose the other account for this observed transfer. No second transaction will be created.'),
          for (final account in choices)
            ListTile(
              title: Text(account.alias ?? account.institution ?? account.type.name),
              subtitle: Text('${account.type.name} - ${account.currency}${account.suffix == null ? '' : ' - ending ${account.suffix}'}'),
              onTap: () => Navigator.pop(context, account.id),
            ),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
      ),
    );
    if (selected == null || !mounted) return;
    setState(() { _busy = true; _error = null; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      await repository.confirmSavingsCounterparty(entryId: widget.transaction.id,
        counterpartyAccountId: selected, expected: _expected,
        expectedAmount: amount, expectedReportDate: date);
      if (mounted) Navigator.pop(context, const TransactionDetailsResult(message: 'Savings account confirmed.'));
    } on StateError {
      if (mounted) setState(() => _error = 'Transfer or account changed. Reopen transaction details and review it.');
    } on DatabaseException {
      AppLogger.error('TransactionDetails', 'Could not confirm savings account');
      if (mounted) setState(() => _error = 'Could not confirm savings account. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showChoicesLoadFailure() {
    if (mounted) setState(() {
      _loading = false;
      _loadFailed = true;
      _error = 'Could not load transaction choices. Please try again.';
    });
  }

  String _categoryName(String? categoryId) {
    if (categoryId == null) return 'Uncategorized';
    for (final category in _categories) {
      if (category.id == categoryId) return category.name;
    }
    return 'Category unavailable';
  }

  String _refundAccountName(String? accountId) {
    if (accountId == null) return 'Unassigned';
    final account = _accounts.where((account) => account.id == accountId).firstOrNull;
    if (account == null) return 'Account unavailable';
    final name = account.alias ?? account.institution ?? 'Account';
    final suffix = account.suffix;
    return suffix == null ? name : '$name · ending $suffix';
  }

  String _refundTargetSummary(LedgerEntry entry, LedgerPaymentComponentKind? kind) {
    final amount = entry.confirmedAmount ?? entry.observation.amount;
    final original = amount == null ? null : formatLedgerMinorUnits(
      BigInt.from(amount.minorUnits).abs(),
      (currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision),
    );
    return [
      _refundTargetDescription(entry, kind),
      'Account: ${_refundAccountName(entry.userSelectedAccountId)}',
      'Category: ${_categoryName(entry.effectiveCategoryId)}',
      if (original != null) 'Original entry: $original',
    ].join('\n');
  }

  Future<void> _pickCategory() async {
    final catalog = _catalog;
    if (catalog == null) return;
    final result = await showDialog<_CategorySelection>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose category'),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.sizeOf(dialogContext).height * 0.55,
          child: CategoryPicker(
            catalog: catalog,
            categories: _categories,
            selectedId: _categoryOverride ? _categoryId : widget.transaction.automaticCategoryId,
            onSelected: (id) => Navigator.of(dialogContext).pop(_CategorySelection(id)),
            onCreatePrivateCategory: () async {
              final id = await showCreatePrivateCategory(dialogContext);
              if (id != null && dialogContext.mounted) {
                Navigator.of(dialogContext).pop(_CategorySelection(id, created: true));
              }
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
        ],
      ),
    );
    if (result == null || !mounted) return;
    if (result.created) {
      setState(() => _busy = true);
      try {
        await _loadChoices();
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (mounted && !_loadFailed) setState(() {
      _categoryId = result.id;
      _categoryOverride = true;
      _appliedLocalSuggestion = false;
      _explicitCategoryChoice = true;
    });
  }

  Future<void> _rememberCategory() async {
    if (_busy || _loading || _loadFailed) return;
    if (_hasPendingChanges) {
      setState(() => _error = 'Save transaction changes first, then reopen its details to remember the category.');
      return;
    }
    final entry = widget.transaction;
    final merchant = entry.observation.merchantLabel;
    final categoryId = entry.userSelectedCategoryId;
    if (entry.userSelectedTreatment != LedgerEntryTreatment.expense || entry.needsReview ||
        !entry.hasCategoryOverride || categoryId == null || merchant == null) {
      setState(() => _error = 'Save a reviewed expense with a merchant and selected category first.');
      return;
    }
    final String key;
    try {
      if (merchant.contains('@')) throw ArgumentError('Invalid category rule key.');
      key = LedgerCategoryRule.normalizeKey(merchant);
    } on ArgumentError {
      setState(() => _error = 'This merchant cannot be used for a local rule.');
      return;
    }
    final accountId = entry.userSelectedAccountId;
    var accountScoped = accountId != null;
    final scope = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: const Text('Remember category for this merchant?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Merchant: $key'),
          Text('Category: ${_categoryName(categoryId)}'),
          const Text('This rule stays on this device.'),
          if (accountId != null)
            SwitchListTile(
              title: const Text('Only for this account'),
              subtitle: Text(_refundAccountName(accountId)),
              value: accountScoped,
              onChanged: (value) => setDialogState(() => accountScoped = value),
            )
          else const Text('Applies to all accounts.'),
          Text(accountScoped
              ? 'Quick Log does not use account-specific rules yet.'
              : 'Quick Log will apply this category when you save a matching expense, unless you choose a category yourself.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, accountScoped), child: const Text('Continue')),
        ],
      )),
    );
    if (scope == null || !mounted) return;
    final rule = LedgerCategoryRule(key: key, accountId: scope ? accountId : null,
      categoryId: categoryId, origin: LedgerCategoryRuleOrigin.userWritten);
    setState(() { _busy = true; _error = null; });
    try {
      final database = await AppDatabase.instance.database;
      final existingRules = await LedgerRepository(database).categoryRules();
      final matches = existingRules.where((item) => item.key == rule.key && item.accountId == rule.accountId).toList();
      if (matches.length > 1) throw StateError('Conflicting rule slot.');
      final existing = matches.isEmpty ? null : matches.single;
      if (existing != null && existing.categoryId != categoryId) {
        if (!mounted) return;
        final replace = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Replace existing rule?'),
            content: Text('Change ${_categoryName(existing.categoryId)} to ${_categoryName(categoryId)} for this merchant and scope?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Replace')),
            ],
          ),
        );
        if (replace != true || !mounted) return;
      }
      await database.transaction((transaction) async {
        final repository = LedgerRepository.inTransaction(transaction);
        final current = await repository.entries(ids: {entry.id});
        final reviews = (await repository.duplicateCandidates())
            .where((review) => review.candidateEntryId == entry.id).toList();
        final duplicateBlocked = reviews.isEmpty
            ? current.isNotEmpty && current.single.possibleDuplicate
            : reviews.single.decision != DuplicateReviewDecision.keepBoth;
        if (current.length != 1 || current.single.userSelectedTreatment != LedgerEntryTreatment.expense ||
            current.single.needsReview || duplicateBlocked ||
            current.single.userSelectedAccountId != entry.userSelectedAccountId ||
            current.single.observation.merchantLabel != merchant ||
            !current.single.hasCategoryOverride || current.single.userSelectedCategoryId != categoryId) {
          throw StateError('Transaction changed.');
        }
        if (existing == null) {
          await repository.createCategoryRule(rule);
        } else if (existing.categoryId != categoryId) {
          await repository.replaceCategoryRule(expected: existing, replacement: rule);
        } else {
          final live = await repository.categoryRules();
          if (!live.any((item) => item.key == existing.key && item.accountId == existing.accountId &&
              item.categoryId == existing.categoryId && item.origin == existing.origin)) {
            throw StateError('Rule changed.');
          }
        }
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Category rule saved on this device.')));
    } on StateError {
      if (mounted) setState(() => _error = 'The transaction or rule changed. Reopen details and try again.');
    } on DatabaseException {
      AppLogger.error('TransactionDetails', 'Could not save category rule');
      if (mounted) setState(() => _error = 'Could not save category rule. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _suggestCategory() async {
    if (_busy || _loading || _loadFailed || !_offlineModel.ready || _offlineModel.busy) return;
    if (_hasPendingChanges) {
      setState(() => _error = 'Save transaction changes before requesting a suggestion.');
      return;
    }
    final catalog = _catalog;
    if (catalog == null) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (widget.allowOnDeviceSuggestion == null ||
          !await widget.allowOnDeviceSuggestion!()) {
        if (mounted) setState(() => _error = 'Review the available live merchant lookup first.');
        return;
      }
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final rules = await repository.categoryRules();
      final proposal = await suggestLocalCategory(
        entry: widget.transaction, catalog: catalog, approvedRules: rules,
        merchantCatalog: widget.merchantCatalog,
        generate: (prompt, {required schema, required maxTokens}) =>
            _offlineModel.generate(prompt, schema: schema, maxTokens: maxTokens),
      );
      if (!mounted) return;
      if (!await widget.allowOnDeviceSuggestion!()) {
        if (mounted) setState(() => _error = 'The saved expense or lookup choice changed. Reopen its details.');
        return;
      }
      if (!mounted) return;
      if (proposal.status == LocalCategoryProposalStatus.localEvidence) {
        setState(() => _error = 'Local category evidence needs review before a suggestion.');
        return;
      }
      final suggested = proposal.categoryId;
      if (suggested == null) {
        setState(() => _error = 'No category suggestion was available.');
        return;
      }
      if (!_categories.any((category) => category.id == suggested && category.isBuiltIn)) {
        throw StateError('Suggested category is unavailable.');
      }
      final name = _categoryName(suggested);
      final apply = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: const Text('Review category suggestion'),
        content: Text('Suggested category: $name\nThis suggestion was generated on this device.'),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Apply'))],
      ));
      if (apply == true && !await widget.allowOnDeviceSuggestion!()) {
        if (mounted) setState(() => _error = 'The saved expense or lookup choice changed. Reopen its details.');
        return;
      }
      if (mounted && apply == true && !_hasPendingChanges) {
        setState(() { _categoryOverride = true; _categoryId = suggested; _appliedLocalSuggestion = true; });
      }
    } on StateError {
      if (mounted) setState(() => _error = 'Local category evidence needs review before a suggestion.');
    } on FormatException {
      if (mounted) setState(() => _error = 'The on-device model returned an invalid suggestion.');
    } on OfflineModelException {
      if (mounted) setState(() => _error = 'Could not generate a suggestion on this device.');
    } on DatabaseException {
      if (mounted) setState(() => _error = 'Could not check local category rules.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  LedgerSelections get _expected => (
    accountId: widget.transaction.userSelectedAccountId,
    treatment: widget.transaction.userSelectedTreatment,
    categoryId: widget.transaction.userSelectedCategoryId,
    needsReview: widget.transaction.needsReview,
    possibleDuplicate: widget.transaction.possibleDuplicate,
  );

  LedgerCorrections get _expectedCorrections => (
    reportDate: widget.transaction.confirmedReportDate,
    amount: widget.transaction.confirmedAmount,
  );

  MinorUnitMoney? get _existingAmount =>
      widget.transaction.confirmedAmount ?? widget.transaction.observation.amount;

  _AmountDirection? _directionOf(MinorUnitMoney? amount) {
    final units = amount?.minorUnits;
    if (units == null || units == 0) return null;
    return units < 0 ? _AmountDirection.outgoing : _AmountDirection.incoming;
  }

  _AmountDirection? get _observedDirection =>
      _directionOf(widget.transaction.observation.amount);

  _AmountDirection? get _direction => switch (_treatment) {
    LedgerEntryTreatment.expense => _AmountDirection.outgoing,
    LedgerEntryTreatment.income ||
    LedgerEntryTreatment.refund ||
    LedgerEntryTreatment.cashback => _AmountDirection.incoming,
    LedgerEntryTreatment.transfer => _observedDirection ??
        _selectedTransferDirection ?? _directionOf(widget.transaction.confirmedAmount),
    LedgerEntryTreatment.ignored => _directionOf(_existingAmount),
    null => null,
  };

  int? get _enteredPaise {
    final input = _enteredAmount;
    return input == null ? null : parseRupeesToPaise(input);
  }

  String? get _amountError {
    if (_enteredAmount == null) return null;
    final units = _enteredPaise;
    if (units == null || units <= 0) return 'Enter a positive amount in rupees.';
    if (_direction == null) {
      return _treatment == LedgerEntryTreatment.transfer
          ? 'Choose the transfer direction.'
          : 'Choose a type with a known direction.';
    }
    return null;
  }

  MinorUnitMoney? get _confirmedAmount {
    if (_enteredAmount == null) return widget.transaction.confirmedAmount;
    final amount = _enteredPaise;
    final direction = _direction;
    if (amount == null || amount <= 0 || direction == null) return null;
    return MinorUnitMoney(
      minorUnits: direction == _AmountDirection.outgoing ? -amount : amount,
      currencyCode: 'INR',
      currencyPrecision: 2,
    );
  }

  DateTime? get _observedReportDay {
    final observation = widget.transaction.observation;
    final date = observation.sourceDate;
    return observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
        ? date?.toLocal()
        : date;
  }

  bool get _needsReview {
    final amount = _confirmedAmount ?? widget.transaction.observation.amount;
    final direction = _directionOf(amount);
    return _amountError != null || _treatment == null || direction == null ||
        (_reportDate ?? _observedReportDay) == null || direction != _direction;
  }

  bool get _hasPendingChanges {
    final entry = widget.transaction;
    return _explicitCategoryChoice || _categoryId != entry.userSelectedCategoryId ||
        _categoryOverride != entry.hasCategoryOverride || _hasNonCategoryChanges;
  }

  bool get _hasNonCategoryChanges {
    final entry = widget.transaction;
    if (_accountId != entry.userSelectedAccountId ||
        _treatment != entry.userSelectedTreatment ||
        !_sameDay(_reportDate, entry.confirmedReportDate) ||
        _amountError != null) {
      return true;
    }
    final updated = _confirmedAmount ?? entry.observation.amount;
    final original = _existingAmount;
    return updated?.minorUnits != original?.minorUnits ||
        updated?.currencyCode != original?.currencyCode ||
        updated?.currencyPrecision != original?.currencyPrecision;
  }

  bool _sameDay(DateTime? first, DateTime? second) =>
      first == null || second == null
          ? first == second
          : first.year == second.year && first.month == second.month &&
              first.day == second.day;

  bool get _amountConflictsWithSplit {
    final split = widget.paymentSplit;
    final amount = _confirmedAmount ?? widget.transaction.observation.amount;
    return split != null && amount != null &&
        (amount.minorUnits != split.observedAmount.minorUnits ||
         amount.currencyCode != split.observedAmount.currencyCode ||
         amount.currencyPrecision != split.observedAmount.currencyPrecision);
  }

  Future<void> _pickReportDate() async {
    FocusScope.of(context).unfocus();
    final first = DateTime(1900);
    final last = DateTime(2200, 12, 31);
    final suggested = _reportDate ?? _observedReportDay;
    final day = await showDatePicker(
      context: context,
      firstDate: first,
      lastDate: last,
      initialDate: suggested != null &&
              !suggested.isBefore(first) && !suggested.isAfter(last)
          ? suggested
          : null,
    );
    if (mounted && day != null) setState(() => _reportDate = day);
  }

  Future<void> _save() async {
    if (_busy || _loading || _loadFailed) return;
    if (_amountError != null) return;
    if (_amountConflictsWithSplit) {
      setState(() => _error = 'Clear the payment breakdown before changing the amount.');
      return;
    }
    if (_appliedLocalSuggestion && _hasNonCategoryChanges) {
      setState(() => _error = 'Transaction details changed. Close and reopen to request a new suggestion.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      final database = await AppDatabase.instance.database;
      Future<void> saveSelections(LedgerRepository repository) => repository.updateSelections(
        id: widget.transaction.id,
        expected: _expected,
        expectedCorrections: _expectedCorrections,
        expectedCategoryOverride: widget.transaction.hasCategoryOverride,
        expectedCategoryNeedsReview: _explicitCategoryChoice
            ? (widget.categoryReviewIsMarked?.call() ?? widget.transaction.categoryNeedsReview) : null,
        resolveCategoryReview: _explicitCategoryChoice,
        expectedAutomaticCategory: _appliedLocalSuggestion
            ? (categoryId: widget.transaction.automaticCategoryId) : null,
        updatedCategoryOverride: _categoryOverride,
        updatedCorrections: (reportDate: _reportDate, amount: _confirmedAmount),
        updated: (
          accountId: _accountId,
          treatment: _treatment,
          categoryId: _categoryId,
          needsReview: _needsReview,
          possibleDuplicate: widget.transaction.possibleDuplicate,
        ),
      );
      final merchant = widget.transaction.observation.merchantLabel;
      if (_appliedLocalSuggestion) {
        await database.transaction((transaction) async {
          final check = widget.allowOnDeviceSuggestionInTransaction;
          if (check == null || !await check(transaction)) {
            throw StateError('Suggestion is no longer eligible.');
          }
          await saveSelections(LedgerRepository.inTransaction(transaction));
        });
      } else if (_treatment == LedgerEntryTreatment.expense &&
          widget.transaction.userSelectedTreatment != LedgerEntryTreatment.expense &&
          widget.transaction.automaticCategoryId == null && merchant != null) {
        await database.transaction((transaction) async {
          final repository = LedgerRepository.inTransaction(transaction);
          await saveSelections(repository);
          final resolution = await resolveExpenseCategoryWithMerchant(
            treatment: _treatment,
            selectedCategoryId: null,
            merchantKey: merchant,
            accountId: _accountId,
            approvedRules: await repository.categoryRules(),
            merchantCatalog: widget.merchantCatalog,
          );
          if (resolution.categoryId != null) {
            await repository.setAutomaticCategory(
              entryId: widget.transaction.id,
              expectedCategoryId: null,
              categoryId: resolution.categoryId,
            );
          }
        });
      } else {
        await saveSelections(LedgerRepository(database));
      }
      if (mounted) Navigator.pop(context, const TransactionDetailsResult());
    } on StateError {
      if (mounted) setState(() {
        _busy = false;
        _error = 'This transaction changed. Close and reopen its details.';
      });
    } on Exception {
      if (mounted) setState(() {
        _busy = false;
        _error = 'Could not update the transaction. Please try again.';
      });
    }
  }

  Future<void> _editPaymentBreakdown() async {
    final amount = _existingAmount;
    if (_busy || amount == null) return;
    if (_hasPendingChanges) {
      setState(() => _error = _amountConflictsWithSplit
          ? 'Restore the current amount before editing the breakdown.'
          : 'Save transaction changes first, then reopen the payment breakdown.');
      return;
    }
    final components = await showPaymentBreakdownDialog(
      context,
      amount: amount,
      components: widget.paymentSplit?.components ?? const [],
    );
    if (!mounted || components == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      await repository.replacePaymentSplit(
        entryId: widget.transaction.id,
        expectedAmount: amount,
        expectedComponents: widget.paymentSplit?.components ?? const [],
        components: components,
      );
      if (mounted) Navigator.pop(context, TransactionDetailsResult(
        message: components.isEmpty
            ? 'Payment breakdown removed.'
            : 'Payment breakdown saved.',
      ));
    } on StateError {
      if (mounted) setState(() {
        _busy = false;
        _error = 'This payment changed. Close and reopen its details.';
      });
    } on DatabaseException {
      AppLogger.error('TransactionDetails', 'Could not save payment breakdown');
      if (mounted) setState(() {
        _busy = false;
        _error = 'Could not save the payment breakdown. Please try again.';
      });
    } on ArgumentError {
      AppLogger.error('TransactionDetails', 'Invalid payment breakdown');
      if (mounted) setState(() {
        _busy = false;
        _error = 'The payment breakdown is invalid. Please check the amounts.';
      });
    }
  }

  Future<void> _delete() async {
    if (_busy || _loading) return;
    setState(() { _busy = true; _error = null; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final deleted = await repository.deleteEntry(
        id: widget.transaction.id,
        expected: _expected,
        expectedCorrections: _expectedCorrections,
      );
      if (mounted) Navigator.pop(context, TransactionDetailsResult(deletedEntry: deleted));
    } on StateError {
      if (mounted) setState(() {
        _busy = false;
        _error = 'This transaction changed. Close and reopen its details.';
      });
    } on Exception {
      if (mounted) setState(() {
        _busy = false;
        _error = 'Could not update the transaction. Please try again.';
      });
    }
  }

  Future<void> _unlinkTransfer() async {
    final matched = widget.matchedTransfer;
    if (_busy || matched == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      await repository.unlinkTransfer(
        outgoingEntryId: matched.link.outgoingEntryId,
        incomingEntryId: matched.link.incomingEntryId,
      );
      if (mounted) {
        Navigator.pop(context, const TransactionDetailsResult(
          message: 'Transfer unlinked. Review both entries.',
        ));
      }
    } on StateError {
      if (mounted) setState(() {
        _busy = false;
        _error = 'This transfer changed. Close and reopen its details.';
      });
    } on DatabaseException {
      AppLogger.error('TransactionDetails', 'Could not unlink transfer');
      if (mounted) setState(() {
        _busy = false;
        _error = 'Could not unlink the transfer. Please try again.';
      });
    }
  }

  Future<void> _changeRefundLink() async {
    if (_busy || _loading || _loadFailed) return;
    final linked = _linkedRefund;
    if (_hasPendingChanges) {
      setState(() => _error = linked == null
          ? 'Save transaction changes first, then reopen its details to link the refund.'
          : 'Save or discard transaction changes before unlinking the refund.');
      return;
    }
    final amount = _existingAmount;
    if (linked == null &&
        (amount == null || amount.minorUnits <= 0 || widget.transaction.needsReview)) {
      setState(() => _error = 'Save a reviewed refund with an amount and date first.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      if (linked == null) {
        final targets = await repository.refundTargetsForEntry(widget.transaction.id);
        if (!mounted) return;
        final target = await _chooseRefundTarget(targets, amount!);
        if (!mounted || target == null) return;
        await repository.linkRefund(
          refundEntryId: widget.transaction.id,
          expenseEntryId: target.entry.id,
          componentKind: target.componentKind,
          expectedRefundAmount: amount,
        );
      } else {
        await repository.unlinkRefund(
          refundEntryId: linked.link.refundEntryId,
          expenseEntryId: linked.link.expenseEntryId,
          componentKind: linked.link.componentKind,
        );
      }
      if (mounted) Navigator.pop(context, TransactionDetailsResult(
        message: linked == null ? 'Refund linked.' : 'Refund unlinked.',
      ));
    } on StateError {
      if (mounted) setState(() =>
          _error = 'This refund or expense changed. Close and reopen its details.');
    } on DatabaseException {
      AppLogger.error('TransactionDetails', 'Could not change refund link');
      if (mounted) setState(() =>
          _error = 'Could not update the refund link. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _linkManualTransfer() async {
    if (_busy || _loading || _loadFailed) return;
    if (_hasPendingChanges) {
      setState(() => _error = 'Save transaction changes first, then reopen its details to link a transfer.');
      return;
    }
    final anchor = widget.transaction;
    final amount = anchor.confirmedAmount ?? anchor.observation.amount;
    if (anchor.userSelectedTreatment != LedgerEntryTreatment.transfer || anchor.needsReview ||
        anchor.userSelectedAccountId == null || amount == null || amount.minorUnits == 0 ||
        (anchor.confirmedReportDate ?? anchor.observation.sourceDate) == null) {
      setState(() => _error = 'Save a reviewed transfer with an account, amount and date first.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      final database = await AppDatabase.instance.database;
      final candidates = await database.transaction((transaction) async {
        final reader = LedgerRepository.inTransaction(transaction);
        final entries = await reader.entries();
        final reviews = await reader.duplicateCandidates();
        final transfers = await reader.transferLinks();
        final refunds = await reader.refundLinks();
        final confirmed = await reader.savingsCounterparties();
        if (confirmed.containsKey(anchor.id)) throw _SavingsConfirmationExists();
        final blocked = <String>{
          ...confirmed.keys,
          for (final link in transfers) ...[link.outgoingEntryId, link.incomingEntryId],
          for (final link in refunds) ...[
            link.refundEntryId, if (link.componentKind == null) link.expenseEntryId,
          ],
        };
        final decisions = {for (final review in reviews) review.candidateEntryId: review.decision};
        bool eligible(LedgerEntry entry) {
          final value = entry.confirmedAmount ?? entry.observation.amount;
          final account = entry.userSelectedAccountId;
          final decision = decisions[entry.id];
          return !blocked.contains(entry.id) && !entry.needsReview &&
              entry.userSelectedTreatment == LedgerEntryTreatment.transfer && account != null &&
              _accounts.any((item) => item.id == account && item.currency == amount.currencyCode) &&
              (decision == DuplicateReviewDecision.keepBoth ||
                  (!decisions.containsKey(entry.id) && !entry.possibleDuplicate)) &&
              (entry.confirmedReportDate ?? entry.observation.sourceDate) != null && value != null &&
              value.currencyCode == amount.currencyCode && value.currencyPrecision == amount.currencyPrecision;
        }
        final current = entries.where((entry) => entry.id == anchor.id).firstOrNull;
        if (current == null || !eligible(current)) throw StateError('Transfer entry is no longer eligible.');
        return entries.where((entry) {
          final value = entry.confirmedAmount ?? entry.observation.amount;
          if (entry.id == anchor.id || !eligible(entry) || entry.userSelectedAccountId == anchor.userSelectedAccountId || value == null ||
              BigInt.from(value.minorUnits) + BigInt.from(amount.minorUnits) != BigInt.zero) return false;
          final first = anchor.observation.provenance;
          final second = entry.observation.provenance;
          return first.sourceReferenceKind == null || first.sourceReferenceKind != second.sourceReferenceKind ||
              first.sourceReference == null || second.sourceReference == null || first.sourceReference == second.sourceReference;
        }).toList();
      });
      if (!mounted) return;
      final selected = await _chooseManualTransfer(candidates);
      if (!mounted || selected == null) return;
      await LedgerRepository(database).confirmManualTransfer(
        outgoing: amount.minorUnits < 0 ? anchor : selected,
        incoming: amount.minorUnits < 0 ? selected : anchor,
      );
      if (mounted) Navigator.pop(context, const TransactionDetailsResult(message: 'Transfer linked.'));
    } on _SavingsConfirmationExists {
      if (mounted) setState(() => _error = 'Clear the savings confirmation before linking a transfer.');
    } on StateError {
      if (mounted) setState(() => _error = 'This transfer changed. Close and reopen its details.');
    } on DatabaseException {
      AppLogger.error('TransactionDetails', 'Could not link transfer');
      if (mounted) setState(() => _error = 'Could not link the transfer. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<LedgerEntry?> _chooseManualTransfer(List<LedgerEntry> entries) {
    LedgerEntry? selected;
    String evidence(LedgerEntry entry) {
      final money = (entry.confirmedAmount ?? entry.observation.amount)!;
      final day = ledgerReportingDay(entry)!;
      return '${_refundAccountName(entry.userSelectedAccountId)}\n'
          '${DateFormat.yMMMd().format(day)} · ${formatLedgerMinorUnits(BigInt.from(money.minorUnits), (currencyCode: money.currencyCode, currencyPrecision: money.currencyPrecision))}';
    }
    return showDialog<LedgerEntry>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('Choose transfer entry'),
        content: SizedBox(
          width: double.maxFinite, height: MediaQuery.sizeOf(context).height * 0.5,
          child: ListView.builder(
            itemCount: entries.isEmpty ? 3 : entries.length + 2,
            itemBuilder: (context, index) {
            if (index == 0) return const Text('Confirm both entries are the same transfer.');
            if (index == 1) return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Current entry: ${evidence(widget.transaction)}'),
            );
            if (entries.isEmpty) return const Text('No eligible transfer entry found.');
            final entry = entries[index - 2];
            return ListTile(
              selected: selected == entry,
              title: Text(entry.observation.merchantLabel ?? 'Unlabeled transaction'),
              subtitle: Text(evidence(entry)),
              trailing: selected == entry ? const Icon(Icons.check) : null,
              onTap: () => update(() => selected = entry),
            );
          }),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          if (entries.isNotEmpty) FilledButton(onPressed: selected == null ? null : () => Navigator.pop(dialogContext, selected), child: const Text('Link transfer'))],
      ),
    ));
  }

  Future<RefundTarget?> _chooseRefundTarget(
    List<RefundTarget> targets,
    MinorUnitMoney amount,
  ) {
    final currency = (
      currencyCode: amount.currencyCode,
      currencyPrecision: amount.currencyPrecision,
    );
    RefundTarget? selected;
    return showDialog<RefundTarget>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Choose refund target'),
          content: targets.isEmpty
              ? const Text('No eligible expense or payment charge can cover this refund.')
              : SizedBox(
                  width: double.maxFinite,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.45,
                    ),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: targets.length,
                      itemBuilder: (context, index) {
                        final target = targets[index];
                        final available = formatLedgerMinorUnits(target.remainingMinorUnits, currency);
                        final isSelected = selected == target;
                        return ListTile(
                          selected: isSelected,
                          title: Text(target.entry.observation.merchantLabel ?? 'Unlabeled transaction'),
                          subtitle: Text(
                            '${_refundTargetSummary(target.entry, target.componentKind)}\n'
                            'Available: $available',
                          ),
                          trailing: isSelected ? const Icon(Icons.check) : null,
                          onTap: () => update(() => selected = target),
                        );
                      },
                    ),
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            if (targets.isNotEmpty)
              FilledButton(
                onPressed: selected == null ? null :
                    () => Navigator.of(dialogContext).pop(selected),
                child: const Text('Link refund'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.transaction;
    final observation = entry.observation;
    final money = observation.amount;
    final amount = money == null ? 'Unknown' : formatLedgerMinorUnits(
      BigInt.from(money.minorUnits),
      (currencyCode: money.currencyCode, currencyPrecision: money.currencyPrecision),
    );
    final sourceDate = observation.sourceCivilDate ??
        (observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
            ? observation.sourceDate?.toLocal() : observation.sourceDate);
    final date = sourceDate == null ? 'Unknown' : DateFormat.yMMMd().format(sourceDate);
    final capture = observation.capturedAt;
    final matched = widget.matchedTransfer;
    final otherObservation = matched?.otherEntry.observation;
    final otherMoney = otherObservation?.amount;
    final otherAmount = otherMoney == null
        ? 'Unknown'
        : formatLedgerMinorUnits(
            BigInt.from(otherMoney.minorUnits),
            (currencyCode: otherMoney.currencyCode, currencyPrecision: otherMoney.currencyPrecision),
          );
    final otherDate = otherObservation?.sourceCivilDate ??
        (otherObservation?.sourceDatePrecision == LedgerEntryDatePrecision.instant
            ? otherObservation?.sourceDate?.toLocal() : otherObservation?.sourceDate);
    final reportDay = _reportDate ?? _observedReportDay;
    final existingAmount = _existingAmount;
    final canEditBreakdown = existingAmount != null && existingAmount.minorUnits < 0 &&
        (widget.paymentSplit != null ||
         entry.userSelectedTreatment == LedgerEntryTreatment.transfer ||
         matched?.link.outgoingEntryId == entry.id);
    final canEditAmount = existingAmount == null ||
        (existingAmount.currencyCode == 'INR' && existingAmount.currencyPrecision == 2);
    final initialAmount = existingAmount == null || !canEditAmount
        ? null
        : _rupeeInput(existingAmount.minorUnits);
    final canMarkReviewed = !_needsReview && !entry.possibleDuplicate;
    final source = switch (observation.provenance.source) {
      LedgerEntrySource.manual => 'Manual entry',
      LedgerEntrySource.notification => 'Notification',
      LedgerEntrySource.pastedAlert => 'Pasted alert',
      LedgerEntrySource.statement => 'Statement',
      LedgerEntrySource.restore => 'Restore',
    };
    return PopScope(
      canPop: !_busy,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Transaction details', style: Theme.of(context).textTheme.titleLarge),
                trailing: IconButton(tooltip: 'Close', onPressed: _busy ? null : () => Navigator.pop(context), icon: const Icon(Icons.close)),
              ),
              Text(observation.merchantLabel ?? 'Transaction', style: Theme.of(context).textTheme.titleMedium),
              Text('Source: $source'),
              const SizedBox(height: 12),
              Text('Observed amount: $amount'),
              Text('Source date: $date'),
              if (capture != null)
                Text('Captured: ${DateFormat.yMMMd().add_jm().format(capture.toLocal())}'),
              const SizedBox(height: 12),
              if (matched != null) ...[
                Text('Matched transfer', style: Theme.of(context).textTheme.titleMedium),
                Text('Other transaction: ${otherObservation?.merchantLabel ?? 'Transaction'}'),
                Text('Account: ${matched.otherAccountLabel}'),
                Text('Observed amount: $otherAmount'),
                Text('Source date: ${otherDate == null ? 'Unknown' : DateFormat.yMMMd().format(otherDate)}'),
                const Text('Unlinking keeps both entries so you can review them.'),
                OutlinedButton(
                  onPressed: _busy ? null : _unlinkTransfer,
                  child: const Text('Unlink transfer'),
                ),
              ] else if (_loading) const LinearProgressIndicator(semanticsLabel: 'Loading transaction choices')
              else ...[
                DropdownButtonFormField<String>(
                  key: const Key('ledger-account'),
                  initialValue: _accountId ?? '',
                  decoration: const InputDecoration(labelText: 'Account', border: OutlineInputBorder()),
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Unassigned')),
                    if (_accountId != null && !_accounts.any((account) => account.id == _accountId))
                      DropdownMenuItem(value: _accountId, child: const Text('Unknown account')),
                    for (final account in _accounts)
                      DropdownMenuItem(value: account.id, child: Text('${account.alias ?? account.institution ?? 'Account'} · ${account.type.name}')),
                  ],
                  onChanged: _busy || _loadFailed ? null : (value) => setState(() => _accountId = value == '' ? null : value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const Key('ledger-treatment'),
                  initialValue: _treatment?.name ?? '',
                  decoration: const InputDecoration(labelText: 'Type', border: OutlineInputBorder()),
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Unresolved')),
                    for (final type in LedgerEntryTreatment.values)
                      DropdownMenuItem(value: type.name, child: Text('${type.name[0].toUpperCase()}${type.name.substring(1)}')),
                  ],
                  onChanged: _busy || _loadFailed ? null : (value) => setState(() => _treatment = value == null || value.isEmpty ? null : LedgerEntryTreatment.values.byName(value)),
                ),
                if (_treatment == LedgerEntryTreatment.transfer && _observedDirection == null) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<_AmountDirection>(
                    initialValue: _direction,
                    decoration: const InputDecoration(
                      labelText: 'Transfer direction',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: _AmountDirection.outgoing, child: Text('Outgoing')),
                      DropdownMenuItem(value: _AmountDirection.incoming, child: Text('Incoming')),
                    ],
                    onChanged: _busy || _loadFailed ? null : (direction) =>
                        setState(() => _selectedTransferDirection = direction),
                  ),
                ] else if (_direction case final direction?)
                  Text('Direction: ${direction.name}'),
                if (canEditAmount) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('ledger-confirmed-amount'),
                    initialValue: initialAmount,
                    enabled: !_busy && !_loadFailed,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Amount (INR)',
                      border: const OutlineInputBorder(),
                      errorText: _amountError,
                    ),
                    onChanged: (text) => setState(() => _enteredAmount = text),
                  ),
                ],
                const SizedBox(height: 12),
                Text(reportDay == null
                    ? 'Report date: Unknown'
                    : 'Report date: ${DateFormat.yMMMd().format(reportDay)}'),
                OutlinedButton(
                  onPressed: _busy || _loadFailed ? null : _pickReportDate,
                  child: const Text('Set report date'),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const Key('ledger-category'),
                  onPressed: _busy || _loadFailed ? null : _pickCategory,
                  child: Text('Category: ${_categoryName(_categoryOverride ? _categoryId : entry.automaticCategoryId)}'),
                ),
                if (entry.categoryNeedsReview)
                  const Text('Review category: the live merchant category is not available in this app version. Choose a category and save.'),
                if (widget.allowOnDeviceSuggestion != null && !entry.categoryNeedsReview && entry.userSelectedTreatment == LedgerEntryTreatment.expense && !entry.needsReview && !entry.possibleDuplicate &&
                    !entry.hasCategoryOverride && entry.automaticCategoryId == null &&
                    entry.observation.merchantLabel != null)
                  ListenableBuilder(listenable: _offlineModel, builder: (context, _) =>
                    _offlineModel.ready ? OutlinedButton(
                      onPressed: _busy || _offlineModel.busy ? null : _suggestCategory,
                      child: const Text('Suggest on device'),
                    ) : const SizedBox.shrink()),
                if (!_categoryOverride) const Text('Using automatic category'),
                if (_categoryOverride)
                  TextButton(
                    onPressed: _busy || _loadFailed ? null : () => setState(() {
                      _categoryOverride = false;
                      _categoryId = null;
                      _appliedLocalSuggestion = false;
                      _explicitCategoryChoice = false;
                    }),
                    child: const Text('Use automatic category'),
                  ),
                if (entry.userSelectedTreatment == LedgerEntryTreatment.expense &&
                    !entry.needsReview && entry.hasCategoryOverride &&
                    entry.userSelectedCategoryId != null && entry.observation.merchantLabel != null)
                  OutlinedButton(
                    onPressed: _busy || _loadFailed ? null : _rememberCategory,
                    child: const Text('Remember category for this merchant'),
                  ),
              ],
              if (matched == null && !_loading && !_loadFailed && !_hasPendingChanges)
                if (_catalog case final categories?)
                  if (widget.merchantControls case final controls?)
                    controls(categories, _busy),
              if (canEditBreakdown)
                OutlinedButton(
                  onPressed: _busy ? null : _editPaymentBreakdown,
                  child: const Text('Payment breakdown'),
                ),
              if (_linkedRefund case final linked?) ...[
                const Text('Linked refund target'),
                ListTile(
                  title: Text(linked.expense.observation.merchantLabel ?? 'Unlabeled transaction'),
                  subtitle: Text(_refundTargetSummary(linked.expense, linked.link.componentKind)),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _changeRefundLink,
                  child: const Text('Unlink refund'),
                ),
              ] else if (matched == null && !_loading && !_loadFailed &&
                  (entry.userSelectedTreatment == LedgerEntryTreatment.refund ||
                   _treatment == LedgerEntryTreatment.refund))
                OutlinedButton(
                  onPressed: _busy ? null : _changeRefundLink,
                  child: const Text('Link refund'),
                ),
              if (matched == null && !_loading && !_loadFailed &&
                  entry.userSelectedTreatment == LedgerEntryTreatment.transfer)
                OutlinedButton(onPressed: _busy ? null : _linkManualTransfer,
                  child: const Text('Find transfer entry')),
              if (matched == null && !_loading && !_loadFailed &&
                  (entry.userSelectedTreatment == LedgerEntryTreatment.transfer || _savingsCounterpartyId != null)) ...[
                if (_savingsCounterpartyId != null)
                  Text('Confirmed other account: $_savingsCounterpartyName'),
                OutlinedButton(onPressed: _busy ? null : _changeSavingsCounterparty,
                  child: Text(_savingsCounterpartyId == null
                      ? 'Confirm other savings account' : 'Clear savings confirmation')),
              ],
              if (_error case final error?) Semantics(liveRegion: true, child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error))),
              const SizedBox(height: 12),
              if (matched == null) FilledButton(
                onPressed: _busy || _loading || _loadFailed || _amountError != null ? null : _save,
                child: Text(entry.needsReview && canMarkReviewed ? 'Save and mark reviewed' : 'Save changes'),
              ),
              TextButton.icon(
                onPressed: _busy || _loading ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete transaction'),
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _refundTargetDescription(LedgerEntry entry, LedgerPaymentComponentKind? kind) {
  final observation = entry.observation;
  final day = entry.confirmedReportDate ??
      (observation.sourceDatePrecision == LedgerEntryDatePrecision.instant
          ? observation.sourceDate?.toLocal() : observation.sourceDate);
  final target = switch (kind) {
    LedgerPaymentComponentKind.interest => 'Interest',
    LedgerPaymentComponentKind.fee => 'Fee',
    LedgerPaymentComponentKind.principal => 'Principal',
    null => 'Whole expense',
  };
  return day == null ? target : '${DateFormat.yMMMd().format(day)} · $target';
}

String _rupeeInput(int signedPaise) {
  final digits = BigInt.from(signedPaise).abs().toString().padLeft(3, '0');
  final decimal = digits.length - 2;
  return '${digits.substring(0, decimal)}.${digits.substring(decimal)}';
}
