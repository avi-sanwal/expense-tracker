import 'dart:async';
import 'dart:ui';
import 'core/logging/app_logger.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException, Transaction;
import 'core/db/app_database.dart';
import 'core/db/ledger_repository.dart';
import 'core/db/v1_backup_snapshot.dart';
import 'core/db/v1_backup_restore.dart';
import 'core/backup/v1_backup_files.dart';
import 'core/backup/restore_coordinator.dart';
import 'core/telemetry_config.dart';
import 'models/account_identity.dart';
import 'models/app_preferences.dart';
import 'models/inr_paise_parser.dart';
import 'models/ledger_category_rule.dart';
import 'models/ledger_entry.dart';
import 'models/ledger_payment_split.dart';
import 'modules/ai_advisor/offline_model_service.dart';
import 'modules/analytics/analytics_service.dart';
import 'modules/categorisation/heuristic_categoriser.dart';
import 'modules/ingestion/alert_parser.dart';
import 'modules/ingestion/statement_reconciliation.dart';
import 'modules/merchant/merchant_details_actions.dart';
import 'modules/categories/built_in_category_catalog.dart';
import 'modules/reports/ledger_spending_report.dart';
import 'ui/format_ledger_money.dart';
import 'ui/merchant_app_composition.dart';
import 'ui/local_suggestion_eligibility.dart';
import 'ui/screens/import_screen.dart';
import 'ui/screens/early_backup_restore_screen.dart';
import 'ui/screens/reports_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/setup_screen.dart';
import 'ui/widgets/quick_log_sheet.dart';
import 'ui/widgets/merchant_transaction_controls.dart';
import 'ui/widgets/transaction_details_sheet.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    AppLogger.unhandledError('FlutterError', 'Uncaught framework error',
        error: details.exception);
  };
  PlatformDispatcher.instance.onError = (error, _) {
    AppLogger.unhandledError('UnhandledAsyncError', 'Uncaught platform error',
        error: error);
    return true;
  };
  await HeuristicCategoriser.loadFromAsset();
  final merchant = await loadMerchantAppComposition(
    requestToken: merchantPlayIntegrityTokenProvider(),
  );
  runApp(ExpenseLogApp(merchant: merchant));
  unawaited(OfflineModelService.instance.initialize());
}

class ExpenseLogApp extends StatelessWidget {
  const ExpenseLogApp({
    super.key,
    this.merchant = const MerchantAppComposition.disabled(),
  });

  final MerchantAppComposition merchant;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Expense Log',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
      ),
      home: _AppStartup(merchant: merchant),
    );
  }
}

typedef _StartupData = ({AppPreferences preferences, Map<String, double> targets});

class _AppStartup extends StatefulWidget {
  const _AppStartup({required this.merchant});

  final MerchantAppComposition merchant;

  @override
  State<_AppStartup> createState() => _AppStartupState();
}

class _AppStartupState extends State<_AppStartup> {
  late Future<_StartupData> _startup = _load();
  bool _openReviewAfterSetup = false;
  bool _openingBackup = false;

  Future<void> _restoreBackup() async {
    if (_openingBackup) return;
    setState(() => _openingBackup = true);
    try {
      final catalog = await BuiltInCategoryCatalog.loadFromAsset();
      final database = await AppDatabase.instance.database;
      _StartupData? restoredSnapshot;
      var dataReplaced = false;
      final coordinator = RestoreCoordinator(
        catalog: catalog,
        pauseNotifications: () async {},
        pauseTelemetry: () async {},
        clearSelectedApps: () => AlertParser.setNotificationApps({}),
        replace: (backup) async {
          await replaceV1Backup(database, backup, catalog);
          dataReplaced = true;
        },
        reload: () async { restoredSnapshot = await _load(); },
        resume: ({required selectionClearAttempted, required selectionCleared,
          required dataReplaced, required reloadSucceeded}) async {},
      );
      if (!mounted) return;
      final restored = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => EarlyBackupRestoreScreen(
          catalog: catalog,
          chooseBackup: const V1BackupFiles(chooseStream: chooseAndroidBackup).choose,
          coordinator: coordinator,
        ),
      ));
      if (!mounted || !dataReplaced) return;
      _openReviewAfterSetup = false;
      final verified = restoredSnapshot;
      if (verified == null) {
        _reloadSettings();
      } else {
        final ready = Future.value(verified);
        setState(() { _startup = ready; });
      }
      if (restored == true && verified != null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Backup restored. Notification app selection was cleared.')));
      }
    } on DatabaseException {
      _showRestoreUnavailable();
    } on FormatException {
      _showRestoreUnavailable();
    } on FlutterError {
      _showRestoreUnavailable();
    } on StateError {
      _showRestoreUnavailable();
    } finally {
      if (mounted) setState(() => _openingBackup = false);
    }
  }

  void _showRestoreUnavailable() {
    AppLogger.error('AppStartup', 'Could not prepare backup restore.');
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Could not prepare restore. Please try again.')));
  }

  Future<_StartupData> _load() async {
    final db = AppDatabase.instance;
    final preferences = await db.getAppPreferences();
    final targets = await db.getTargets();
    return (preferences: preferences, targets: targets);
  }

  Future<void> _finishSetup({
    required double monthlyLimit,
    required double yearlyLimit,
    required bool telemetryEnabled,
    bool openReview = false,
  }) async {
    await AppDatabase.instance.finishSetup(
      monthlyLimit: monthlyLimit,
      yearlyLimit: yearlyLimit,
      telemetryEnabled: telemetryEnabled,
    );
    if (mounted) {
      _openReviewAfterSetup = openReview;
      _reloadSettings();
    }
  }

  Future<bool> _hasReviewItems() async {
    final database = await AppDatabase.instance.database;
    return database.transaction((transaction) async {
      final repository = LedgerRepository.inTransaction(transaction);
      final entries = await repository.entries();
      final duplicates = await repository.duplicateCandidates();
      final transfers = await repository.transferLinks();
      final refunds = await repository.refundLinks();
      final splits = await repository.paymentSplitsByEntryId();
      final now = DateTime.now();
      var earliest = DateTime.utc(now.year);
      var latest = DateTime.utc(now.year, now.month, now.day);
      for (final entry in entries) {
        final day = ledgerReportingDay(entry);
        if (day == null) continue;
        if (day.isBefore(earliest)) earliest = day;
        if (day.isAfter(latest)) latest = day;
      }
      final report = LedgerSpendingReport.forPeriod(entries,
        startDate: earliest,
        endDateExclusive: DateTime.utc(latest.year, latest.month, latest.day + 1),
        duplicateReviews: duplicates, transferLinks: transfers,
        refundLinks: refunds, paymentSplitsByEntryId: splits,
      );
      return report.reviewEntries.isNotEmpty || report.undatedReviewEntries.isNotEmpty;
    });
  }

  void _reloadSettings() {
    final next = _load();
    setState(() {
      _startup = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_StartupData>(
      future: _startup,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(
              child: CircularProgressIndicator(semanticsLabel: 'Loading your settings'),
            ),
          );
        }
        if (snapshot.hasError) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Could not load your settings.'),
                  FilledButton(
                    onPressed: _reloadSettings,
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
          );
        }
        final data = snapshot.requireData;
        if (data.preferences.setupCompleted) {
          final openReview = _openReviewAfterSetup;
          _openReviewAfterSetup = false;
          return AppShell(
            initialTelemetryEnabled: data.preferences.telemetryEnabled,
            initialReviewOnly: openReview,
            merchant: widget.merchant,
          );
        }
        return SetupScreen(
          monthlyLimit: data.targets['monthly']!,
          yearlyLimit: data.targets['yearly']!,
          telemetryRecipient: TelemetryConfig.endpoint?.host,
          initialStep: data.preferences.setupStep,
          initialAssistanceChoice: data.preferences.assistanceChoice,
          merchantAvailability: widget.merchant.availability,
          onProgress: AppDatabase.instance.saveSetupProgress,
          onFinish: _finishSetup,
          hasReviewItems: _hasReviewItems,
          onRestoreBackup: _openingBackup ? null : _restoreBackup,
          restoreBusy: _openingBackup,
          onFinishAndReview: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) =>
              _finishSetup(monthlyLimit: monthlyLimit, yearlyLimit: yearlyLimit,
                  telemetryEnabled: telemetryEnabled, openReview: true),
        );
      },
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    this.initialTelemetryEnabled = false,
    this.initialReviewOnly = false,
    this.merchant = const MerchantAppComposition.disabled(),
  });

  final bool initialTelemetryEnabled;
  final bool initialReviewOnly;
  final MerchantAppComposition merchant;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  final _db = AppDatabase.instance;
  static const _inr = (currencyCode: 'INR', currencyPrecision: 2);

  int _tabIndex = 0;
  List<LedgerEntry> _items = [];
  List<DuplicateReview> _duplicateReviews = [];
  List<TransferLink> _transferLinks = [];
  Map<String, String> _savingsCounterparties = {};
  List<RefundLink> _refundLinks = [];
  Map<String, LedgerPaymentSplit> _paymentSplitsByEntryId = {};
  List<Account> _accounts = [];
  List<LedgerCategory> _categories = [];
  bool _hasSnapshot = false;
  bool _loadFailed = false;
  int _loadGeneration = 0;
  double _monthlyLimit = 25000;
  double _yearlyLimit = 300000;
  late bool _telemetryEnabled = widget.initialTelemetryEnabled;
  bool _savingTelemetryChoice = false;
  late bool _reviewOnly = widget.initialReviewOnly;
  final Set<String> _resolvingDuplicates = {};
  StreamSubscription<String>? _notifSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reload();
    _syncTelemetry();
    _notifSub = AlertParser.liveNotificationStream.listen(_saveNotification);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _syncTelemetry();
  }

  void _syncTelemetry() {
    if (_telemetryEnabled && !_savingTelemetryChoice) {
      unawaited(AnalyticsService.syncPending());
    }
  }

  Future<void> _setTelemetryEnabled(bool enabled) async {
    _savingTelemetryChoice = true;
    if (!enabled) AnalyticsService.cancelPendingSync();
    try {
      await _db.setTelemetryEnabled(enabled);
    } finally {
      _savingTelemetryChoice = false;
    }
    if (!mounted) return;
    setState(() => _telemetryEnabled = enabled);
    _syncTelemetry();
  }

  Future<void> _reload() async {
    final generation = ++_loadGeneration;
    try {
      final database = await _db.database;
      final snapshot = await database.transaction((transaction) async {
        final repository = LedgerRepository.inTransaction(transaction);
        return (
          entries: await repository.entries(),
          duplicateReviews: await repository.duplicateCandidates(),
          transferLinks: await repository.transferLinks(),
          savingsCounterparties: await repository.savingsCounterparties(),
          refundLinks: await repository.refundLinks(),
          paymentSplitsByEntryId: await repository.paymentSplitsByEntryId(),
          accounts: await repository.accounts(),
          categories: await repository.categories(),
        );
      });
      final targets = await _db.getTargets();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _items = snapshot.entries;
        _duplicateReviews = snapshot.duplicateReviews;
        _transferLinks = snapshot.transferLinks;
        _savingsCounterparties = snapshot.savingsCounterparties;
        _refundLinks = snapshot.refundLinks;
        _paymentSplitsByEntryId = snapshot.paymentSplitsByEntryId;
        _accounts = snapshot.accounts;
        _categories = snapshot.categories;
        _monthlyLimit = targets['monthly']!;
        _yearlyLimit = targets['yearly']!;
        _hasSnapshot = true;
        _loadFailed = false;
      });
    } on DatabaseException {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _loadFailed = true);
    } on StateError {
      if (!mounted || generation != _loadGeneration) return;
      AppLogger.error('AppShell', 'Could not load ledger data');
      setState(() => _loadFailed = true);
    } on ArgumentError {
      if (!mounted || generation != _loadGeneration) return;
      AppLogger.error('AppShell', 'Could not load ledger data');
      setState(() => _loadFailed = true);
    }
  }

  Future<void> _saveNotification(String raw) async {
    try {
      if (await AlertParser.processAndSave(raw)) await _reload();
    } on DatabaseException {
      AppLogger.error('AppShell', 'Could not save notification to the ledger');
      if (mounted) _showMessage('Could not save the notification.');
    }
  }

  LedgerSpendingReport _report(DateTime start, DateTime end) =>
      LedgerSpendingReport.forPeriod(
        _items,
        startDate: start,
        endDateExclusive: end,
        duplicateReviews: _duplicateReviews,
        transferLinks: _transferLinks,
        refundLinks: _refundLinks,
        paymentSplitsByEntryId: _paymentSplitsByEntryId,
      );

  Future<void> _openQuickLogSheet() async {
    final result = await showQuickLogSheet(context, merchantCatalog: widget.merchant.features?.catalog);
    if (!mounted || result == null) return;
    await _reload();
    if (!mounted) return;
    _showMessage(result);
  }

  void _showMessage(String message, {SnackBarAction? action}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message), action: action));
  }

  Future<void> _openTransaction(
    LedgerEntry transaction,
    ({TransferLink link, LedgerEntry otherEntry, String otherAccountLabel})?
        matchedTransfer,
  ) async {
    final features = widget.merchant.features;
    final catalog = features?.catalog;
    MerchantDetailsActions? merchantActions;
    var categoryReviewMarked = transaction.categoryNeedsReview;
    var categoryReviewChanged = false;
    Future<bool>? pendingCategoryReview;
    final localSuggestion = LocalSuggestionEligibility(
      entry: transaction,
      readCurrent: () => _readMerchantSnapshot(transaction.id, forLookup: true),
      remoteConfigured: features?.lookup != null && catalog != null,
      actions: () => merchantActions,
    );
    final result = await showTransactionDetailsSheet(
      context,
      transaction,
      matchedTransfer: matchedTransfer,
      paymentSplit: _paymentSplitsByEntryId[transaction.id],
      merchantCatalog: catalog,
      categoryReviewIsMarked: () => categoryReviewMarked,
      allowOnDeviceSuggestion: localSuggestion.allowsSuggestion,
      allowOnDeviceSuggestionInTransaction: (executor) async =>
          localSuggestion.allowsSnapshot(await _readMerchantSnapshot(
            transaction.id, forLookup: true, executor: executor,
          )),
      merchantControls: catalog == null || !widget.merchant.availability.available
          ? null
          : (categories, blocked) => MerchantTransactionControls(
              entry: transaction,
              categories: categories,
              blocked: blocked,
              actions: merchantActions = MerchantDetailsActions(
                catalog: catalog,
                builtInCategories: categories,
                networkMerchantIds: widget.merchant.networkMerchantIds,
                mccMap: widget.merchant.mccMap,
                lookup: features?.lookup?.lookup,
              ),
              contribution: features?.contribution,
              onLookupOutcome: localSuggestion.recordOutcome,
              markUnknownCategoryForReview: (evidence) {
                Future<bool> mark() async {
                  final database = await _db.database;
                  final marked = await database.transaction((executor) async {
                    final current = await _readMerchantSnapshot(
                      transaction.id, forLookup: true, executor: executor,
                    );
                    if (current == null || !evidence.matches(current) ||
                        current.preferences.merchantLookupChoice != MerchantChoice.allow ||
                        !(merchantActions?.canOfferLookup(current.entry) ?? false)) {
                      return false;
                    }
                    await LedgerRepository.inTransaction(executor)
                        .markCategoryNeedsReview(transaction.id);
                    return true;
                  });
                  if (marked) {
                    categoryReviewMarked = true;
                    categoryReviewChanged = true;
                  }
                  return marked;
                }
                return pendingCategoryReview = mark();
              },
              readSaved: (forLookup) =>
                  _readMerchantSnapshot(transaction.id, forLookup: forLookup),
            ),
    );
    var categoryReviewFailed = false;
    if (pendingCategoryReview != null) {
      try {
        categoryReviewFailed = !await pendingCategoryReview!;
      } on DatabaseException {
        categoryReviewFailed = true;
      } on StateError {
        categoryReviewFailed = true;
      }
    }
    if (!mounted) return;
    if (categoryReviewFailed && result == null) {
      _showMessage('Could not mark this expense for category review. Reopen details and try again.');
    }
    if (result == null && !categoryReviewChanged) return;
    await _reload();
    if (!mounted || result == null) return;
    final deletedEntry = result.deletedEntry;
    if (deletedEntry == null) {
      _showMessage(result.message);
      return;
    }
    _showMessage('Transaction deleted.', action: SnackBarAction(
      label: 'Undo',
      onPressed: () async {
        try {
          final repository = LedgerRepository(await _db.database);
          await repository.restoreDeletedEntry(deletedEntry);
          await _reload();
          if (mounted) _showMessage('Transaction restored.');
        } on DatabaseException {
          if (mounted) _showMessage('Could not restore the transaction.');
        } on StateError {
          if (mounted) _showMessage('Could not restore the transaction.');
        }
      },
    ));
  }

  Future<MerchantTransactionSnapshot?> _readMerchantSnapshot(
    String id, {
    required bool forLookup,
    Transaction? executor,
  }) async {
    Future<MerchantTransactionSnapshot?> read(Transaction transaction) async {
      final repository = LedgerRepository.inTransaction(transaction);
      final entry = (await repository.entries(ids: {id})).singleOrNull;
      if (entry == null) return null;
      return (
        entry: entry,
        approvedRules: forLookup ? await repository.categoryRules() : const <LedgerCategoryRule>[],
        preferences: await _db.getAppPreferences(executor: transaction),
        sourceMcc: null,
      );
    }
    if (executor != null) return read(executor);
    final database = await _db.database;
    return database.transaction(read);
  }

  Future<void> _resolveDuplicate(
    String id,
    DuplicateReviewDecision decision, {
    required DuplicateReview? recorded,
    String? originalId,
  }) async {
    if (_resolvingDuplicates.contains(id)) return;
    setState(() => _resolvingDuplicates.add(id));
    try {
      final database = await _db.database;
      if (recorded != null) {
        await LedgerRepository(database).resolveDuplicateCandidate(
          candidateEntryId: id,
          originalEntryId: recorded.originalEntryId,
          decision: decision,
        );
      } else if (decision == DuplicateReviewDecision.keepBoth) {
        await LedgerRepository(database).keepUnlinkedPossibleDuplicate(id);
      } else {
        await database.transaction((transaction) async {
          final repository = LedgerRepository.inTransaction(transaction);
          final entries = await repository.entries();
          final reviews = await repository.duplicateCandidates();
          final candidate = entries.where((entry) => entry.id == id).firstOrNull;
          if (candidate == null || !candidate.possibleDuplicate ||
              reviews.any((review) => review.candidateEntryId == id) ||
              originalId == null ||
              !_possibleOriginals(candidate, entries, reviews)
                  .any((entry) => entry.id == originalId)) {
            throw StateError('Possible duplicate or original has changed.');
          }
          await repository.recordDuplicateCandidate(
            candidateEntryId: id,
            originalEntryId: originalId,
          );
          await repository.resolveDuplicateCandidate(
            candidateEntryId: id,
            originalEntryId: originalId,
            decision: decision,
          );
        });
      }
      await _reload();
    } on StateError {
      await _reload();
      _showDuplicateResolutionError();
    } on DatabaseException {
      _showDuplicateResolutionError();
    } finally {
      if (mounted) setState(() => _resolvingDuplicates.remove(id));
    }
  }

  void _showDuplicateResolutionError() {
    AppLogger.error('AppShell', 'Could not update duplicate review');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not update this transaction. Please try again.')),
    );
  }

  Future<void> _reopenDuplicate(DuplicateReview review) async {
    final id = review.candidateEntryId;
    if (_resolvingDuplicates.contains(id)) return;
    setState(() => _resolvingDuplicates.add(id));
    try {
      await LedgerRepository(await _db.database).reopenDuplicateCandidate(
        candidateEntryId: id,
        originalEntryId: review.originalEntryId,
        decision: review.decision!,
      );
      await _reload();
    } on StateError {
      await _reload();
      _showDuplicateResolutionError();
    } on DatabaseException {
      _showDuplicateResolutionError();
    } finally {
      if (mounted) setState(() => _resolvingDuplicates.remove(id));
    }
  }

  List<LedgerEntry> _possibleOriginals(
    LedgerEntry candidate,
    List<LedgerEntry> entries,
    List<DuplicateReview> reviews,
  ) {
    final byId = {for (final review in reviews) review.candidateEntryId: review};
    final originals = entries.where((entry) {
      if (entry.id == candidate.id) return false;
      final review = byId[entry.id];
      return review == null
          ? !entry.possibleDuplicate
          : review.decision == DuplicateReviewDecision.keepBoth;
    }).toList();
    final matchedIds = findPossibleStatementDuplicates(
      [candidate], originals, candidate.userSelectedAccountId,
    )[candidate.id];
    return originals.where((entry) => matchedIds?.contains(entry.id) ?? false).toList();
  }

  Future<void> _reviewDuplicate(LedgerEntry candidate, DuplicateReview? recorded) async {
    final originals = recorded == null
        ? _possibleOriginals(candidate, _items, _duplicateReviews)
        : _items.where((entry) => entry.id == recorded.originalEntryId).toList();
    if (recorded != null && originals.isEmpty) {
      _showDuplicateResolutionError();
      await _reload();
      return;
    }
    LedgerEntry? original = recorded == null ? null : originals.single;
    final decision = await showDialog<DuplicateReviewDecision>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setDialogState) {
        return AlertDialog(
          title: const Text('Review possible duplicate'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (recorded == null && originals.isNotEmpty)
                DropdownButtonFormField<LedgerEntry>(
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Choose possible original'),
                  items: [
                    for (final (index, entry) in originals.indexed)
                      DropdownMenuItem(
                        value: entry,
                        child: Text('${index + 1}. ${entry.observation.merchantLabel ?? 'Transaction'}',
                          overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => setDialogState(() => original = value),
                ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _duplicateSummary('New entry', candidate)),
                  const SizedBox(width: 12),
                  Expanded(child: original == null
                      ? Text(originals.isEmpty ? 'No matching original' : 'Select an original to compare')
                      : _duplicateSummary('Possible original', original!)),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(context, DuplicateReviewDecision.keepBoth),
              child: const Text('Keep separate'),
            ),
            FilledButton(
              onPressed: original == null ? null :
                  () => Navigator.pop(context, DuplicateReviewDecision.duplicate),
              child: const Text('Mark duplicate'),
            ),
          ],
        );
      }),
    );
    if (!mounted || decision == null) return;
    await _resolveDuplicate(candidate.id, decision, recorded: recorded, originalId: original?.id);
  }

  String _accountLabel(LedgerEntry entry) {
    final account = _accounts.where((account) => account.id == entry.userSelectedAccountId).firstOrNull;
    return account?.alias ?? account?.institution ?? (account == null ? 'Unassigned' : 'Account');
  }

  Widget _duplicateSummary(String label, LedgerEntry entry) {
    final date = ledgerReportingDay(entry);
    final source = switch (entry.observation.provenance.source) {
      LedgerEntrySource.manual => 'Manual entry',
      LedgerEntrySource.notification => 'Notification',
      LedgerEntrySource.pastedAlert => 'Pasted alert',
      LedgerEntrySource.statement => 'Statement',
      LedgerEntrySource.restore => 'Restore',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        Text(entry.observation.merchantLabel ?? 'Transaction'),
        Text(date == null ? 'Date unknown' : DateFormat.yMMMd().format(date)),
        Text(_entryAmount(entry)),
        Text(_accountLabel(entry)),
        Text(source),
      ],
    );
  }

  String _entryAmount(LedgerEntry entry) {
    final amount = entry.confirmedAmount ?? entry.observation.amount;
    return amount == null ? 'Amount unknown' : formatLedgerMinorUnits(
      BigInt.from(amount.minorUnits),
      (currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision),
    );
  }

  Widget _buildDashboard() {
    final now = DateTime.now();
    final monthly = _report(
      DateTime(now.year, now.month),
      DateTime(now.year, now.month + 1),
    );
    final yearly = _report(DateTime(now.year), DateTime(now.year + 1));
    var earliest = DateTime.utc(now.year);
    var latest = DateTime.utc(now.year, now.month, now.day);
    for (final entry in _items) {
      final day = ledgerReportingDay(entry);
      if (day == null) continue;
      if (day.isBefore(earliest)) earliest = day;
      if (day.isAfter(latest)) latest = day;
    }
    final activity = _report(
      earliest,
      DateTime.utc(latest.year, latest.month, latest.day + 1),
    );
    final reviewItems = [...activity.reviewEntries, ...activity.undatedReviewEntries];
    final reviewIds = reviewItems.map((entry) => entry.id).toSet();
    final displayItems = [...(_reviewOnly ? reviewItems : _items)];
    displayItems.sort((first, second) {
      final a = ledgerReportingDay(first);
      final b = ledgerReportingDay(second);
      if (a == null) return b == null ? 0 : 1;
      return b == null ? -1 : b.compareTo(a);
    });
    final reviews = {
      for (final review in _duplicateReviews) review.candidateEntryId: review,
    };
    final entriesById = {for (final entry in _items) entry.id: entry};
    final transfersByEntryId = <String, TransferLink>{
      for (final link in _transferLinks) ...{
        link.outgoingEntryId: link,
        link.incomingEntryId: link,
      },
    };
    final monthlyLimit = parseRupeesToPaise(_monthlyLimit.toStringAsFixed(2));
    final yearlyLimit = parseRupeesToPaise(_yearlyLimit.toStringAsFixed(2));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        if (monthlyLimit != null && monthlyLimit > 0)
          _TargetCard(
            title: 'Monthly Expense Target',
            value: monthly.expensesByCurrency[_inr]?.totalMinorUnits ?? BigInt.zero,
            limit: BigInt.from(monthlyLimit),
            showRemaining: true,
          ),
        const SizedBox(height: 8),
        if (yearlyLimit != null && yearlyLimit > 0)
          _TargetCard(
            title: 'Yearly Expense Target',
            value: yearly.expensesByCurrency[_inr]?.totalMinorUnits ?? BigInt.zero,
            limit: BigInt.from(yearlyLimit),
          ),
        for (final (label, report, limit) in [
          ('This month', monthly, monthlyLimit),
          ('This year', yearly, yearlyLimit),
        ])
          for (final expense in report.expensesByCurrency.entries)
            if (expense.key != _inr || limit == null || limit <= 0)
              ListTile(
                title: Text('$label spending'),
                trailing: Text(formatLedgerMinorUnits(expense.value.totalMinorUnits, expense.key)),
              ),
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            const Text('Recent Activity', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            FilterChip(
              label: Text('Needs Review (${reviewItems.length})'),
              selected: _reviewOnly,
              onSelected: (value) => setState(() => _reviewOnly = value),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (displayItems.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(child: Text(_reviewOnly
                ? 'No transactions need review.'
                : 'No transactions yet. Tap Log to add one.')),
          )
        else
          for (final entry in displayItems)
            _buildEntry(
              entry,
              reviews[entry.id],
              reviewIds.contains(entry.id),
              transfersByEntryId[entry.id],
              entriesById,
              activity.unresolvedPaymentMinorUnitsByEntryId[entry.id],
            ),
      ],
    );
  }

  Widget _buildEntry(
    LedgerEntry entry,
    DuplicateReview? review,
    bool needsReview,
    TransferLink? transferLink,
    Map<String, LedgerEntry> entriesById,
    BigInt? unresolvedPayment,
  ) {
    final observation = entry.observation;
    final amount = entry.confirmedAmount ?? observation.amount;
    final date = ledgerReportingDay(entry);
    final decision = review?.decision;
    final pending = decision == null &&
        (entry.possibleDuplicate || review != null);
    final otherEntry = transferLink == null
        ? null
        : entriesById[entry.id == transferLink.outgoingEntryId
            ? transferLink.incomingEntryId
            : transferLink.outgoingEntryId];
    final matchedTransfer = transferLink == null || otherEntry == null
        ? null
        : (
            link: transferLink,
            otherEntry: otherEntry,
            otherAccountLabel: _accountLabel(otherEntry),
          );
    return Card(
      child: Column(children: [
        ListTile(
          title: Text(observation.merchantLabel ?? 'Transaction',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text([
            date == null ? 'Date unknown' : DateFormat.yMMMd().format(date),
            if (transferLink != null)
              'Matched transfer'
            else
              entry.userSelectedTreatment?.name.toUpperCase() ?? 'Treatment unconfirmed',
            if (transferLink == null && entry.userSelectedTreatment == LedgerEntryTreatment.transfer)
              'No matched leg',
            if (pending) 'Possible duplicate (excluded from totals)',
            if (decision == DuplicateReviewDecision.duplicate) 'Duplicate (excluded from totals)',
            if (needsReview && !pending) 'Needs review',
            if (unresolvedPayment != null && amount != null)
              'Unresolved payment: ${formatLedgerMinorUnits(unresolvedPayment, (currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision))}',
          ].join(' · ')),
          onTap: () => _openTransaction(entry, matchedTransfer),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _entryAmount(entry),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
        if (pending)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _resolvingDuplicates.contains(entry.id) ? null :
                  () => _reviewDuplicate(entry, review),
              child: const Text('Review duplicate'),
            ),
          ),
        if (review != null && decision != null)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _resolvingDuplicates.contains(entry.id) ? null :
                  () => _reopenDuplicate(review),
              child: const Text('Reopen duplicate review'),
            ),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      _buildDashboard(),
      ReportsScreen(
        entries: _items,
        accounts: _accounts,
        savingsCounterparties: _savingsCounterparties,
        categories: _categories,
        duplicateReviews: _duplicateReviews,
        transferLinks: _transferLinks,
        refundLinks: _refundLinks,
        paymentSplitsByEntryId: _paymentSplitsByEntryId,
        monthlyLimit: _monthlyLimit,
        onRefresh: _reload,
      ),
      ImportScreen(
        onImported: _reload,
        onReviewRequested: () => setState(() {
          _tabIndex = 0;
          _reviewOnly = true;
        }),
      ),
      SettingsScreen(
        monthlyLimit: _monthlyLimit,
        yearlyLimit: _yearlyLimit,
        telemetryEnabled: _telemetryEnabled,
        telemetryRecipient: TelemetryConfig.endpoint?.host,
        onTelemetryChanged: _setTelemetryEnabled,
        merchantAvailability: widget.merchant.availability,
        onSaveBackup: () async {
          final backup = await readV1BackupSnapshot(await _db.database);
          return const V1BackupFiles(chooseStream: chooseAndroidBackup).save(backup);
        },
        onUpdated: _reload,
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Personal Expense Log')),
      floatingActionButton: _tabIndex == 0
          ? FloatingActionButton.extended(
              onPressed: _openQuickLogSheet,
              icon: const Icon(Icons.add),
              label: const Text('Log'),
            )
          : null,
      body: _loadFailed && _tabIndex <= 1
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Could not load the ledger.'),
                  FilledButton(
                    onPressed: _reload,
                    child: const Text('Try again'),
                  ),
                ],
              ),
            )
          : !_hasSnapshot && _tabIndex <= 1
              ? const Center(
                  child: CircularProgressIndicator(
                    semanticsLabel: 'Loading the ledger',
                  ),
                )
              : screens[_tabIndex],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) {
          if (idx == _tabIndex) return;
          final messenger = ScaffoldMessenger.of(context);
          messenger.clearSnackBars();
          messenger.removeCurrentSnackBar();
          setState(() => _tabIndex = idx);
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), label: 'Dashboard'),
          NavigationDestination(icon: Icon(Icons.pie_chart_outline), label: 'Reports'),
          NavigationDestination(icon: Icon(Icons.upload_file_outlined), label: 'Import'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
        ],
      ),
    );
  }
}

class _TargetCard extends StatelessWidget {
  final String title;
  final BigInt value;
  final BigInt limit;
  final bool showRemaining;

  const _TargetCard({required this.title, required this.value, required this.limit, this.showRemaining = false});

  @override
  Widget build(BuildContext context) {
    final progressUnits = value.isNegative ? BigInt.zero : value;
    final pct = progressUnits >= limit
        ? 1.0
        : ((progressUnits * BigInt.from(10000)) ~/ limit).toInt() / 10000;
    final theme = Theme.of(context);
    final color = value > limit ? theme.colorScheme.error : (pct >= 0.8 ? Colors.amber[800] : theme.colorScheme.primary);
    final remaining = limit - value;
    final formattedRemaining = formatLedgerMinorUnits(remaining.abs(), _AppShellState._inr);
    final budgetStatus = remaining.isNegative
        ? '$formattedRemaining over budget'
        : '$formattedRemaining left this month';
    return Card(
      color: showRemaining
          ? (remaining.isNegative ? theme.colorScheme.errorContainer : theme.colorScheme.primaryContainer)
          : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            if (showRemaining) ...[
              const SizedBox(height: 6),
              Text(
                budgetStatus,
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: remaining.isNegative
                      ? theme.colorScheme.onErrorContainer
                      : theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ],
            const SizedBox(height: 4),
            Text(
              '${formatLedgerMinorUnits(value, _AppShellState._inr)} / '
              '${formatLedgerMinorUnits(limit, _AppShellState._inr)}',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: pct, color: color, minHeight: 8, borderRadius: BorderRadius.circular(4), semanticsLabel: title),
          ],
        ),
      ),
    );
  }
}
