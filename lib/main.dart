import 'dart:async';
import 'dart:ui';
import 'core/logging/app_logger.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;
import 'core/db/app_database.dart';
import 'core/telemetry_config.dart';
import 'models/app_preferences.dart';
import 'models/transaction_item.dart';
import 'modules/ai_advisor/offline_model_service.dart';
import 'modules/analytics/analytics_service.dart';
import 'modules/categorisation/heuristic_categoriser.dart';
import 'modules/ingestion/alert_parser.dart';
import 'ui/screens/import_screen.dart';
import 'ui/screens/reports_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/setup_screen.dart';
import 'ui/widgets/quick_log_sheet.dart';
import 'ui/widgets/transaction_details_sheet.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    AppLogger.error('FlutterError', details.exceptionAsString(), error: details.exception, stackTrace: details.stack);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLogger.error('UnhandledAsyncError', 'Uncaught platform error', error: error, stackTrace: stack);
    return true;
  };
  await HeuristicCategoriser.loadFromAsset();
  runApp(const ExpenseLogApp());
  unawaited(OfflineModelService.instance.initialize());
}

class ExpenseLogApp extends StatelessWidget {
  const ExpenseLogApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Expense Log',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
        useMaterial3: true,
      ),
      home: const _AppStartup(),
    );
  }
}

typedef _StartupData = ({AppPreferences preferences, Map<String, double> targets});

class _AppStartup extends StatefulWidget {
  const _AppStartup();

  @override
  State<_AppStartup> createState() => _AppStartupState();
}

class _AppStartupState extends State<_AppStartup> {
  late Future<_StartupData> _startup = _load();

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
  }) async {
    await AppDatabase.instance.finishSetup(
      monthlyLimit: monthlyLimit,
      yearlyLimit: yearlyLimit,
      telemetryEnabled: telemetryEnabled,
    );
    if (mounted) _reloadSettings();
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
          return AppShell(initialTelemetryEnabled: data.preferences.telemetryEnabled);
        }
        return SetupScreen(
          monthlyLimit: data.targets['monthly']!,
          yearlyLimit: data.targets['yearly']!,
          telemetryRecipient: TelemetryConfig.endpoint?.host,
          onFinish: _finishSetup,
        );
      },
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, this.initialTelemetryEnabled = false});

  final bool initialTelemetryEnabled;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  final _db = AppDatabase.instance;
  final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2)
    ..minimumFractionDigits = 0;

  int _tabIndex = 0;
  List<TransactionItem> _items = [];
  double _monthlyLimit = 25000;
  double _yearlyLimit = 300000;
  late bool _telemetryEnabled = widget.initialTelemetryEnabled;
  bool _savingTelemetryChoice = false;
  bool _reviewOnly = false;
  final Set<int> _resolvingDuplicates = {};
  StreamSubscription<String>? _notifSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reload();
    _syncTelemetry();
    _notifSub = AlertParser.liveNotificationStream.listen((raw) async {
      await AlertParser.processAndSave(raw, source: 'notification');
      _reload();
    });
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
    final items = await _db.getAllTransactions();
    final targets = await _db.getTargets();
    if (!mounted) return;
    setState(() {
      _items = items;
      _monthlyLimit = targets['monthly']!;
      _yearlyLimit = targets['yearly']!;
    });
  }

  double _netExpense({required bool monthlyOnly}) {
    final now = DateTime.now();
    return _items.where((tx) {
      if (tx.possibleDuplicate || tx.type == TransactionType.transfer || tx.type == TransactionType.savings) return false;
      final local = tx.timestamp.toLocal();
      if (monthlyOnly) return local.year == now.year && local.month == now.month;
      return local.year == now.year;
    }).fold(0.0, (sum, tx) => tx.type == TransactionType.refund ? sum - tx.amount : sum + tx.amount);
  }

  double _monthlySavings() {
    final now = DateTime.now();
    return _items
        .where((tx) {
          final local = tx.timestamp.toLocal();
          return !tx.possibleDuplicate && tx.type == TransactionType.savings && local.year == now.year && local.month == now.month;
        })
        .fold(0.0, (sum, tx) => sum + tx.amount);
  }

  Future<void> _openQuickLogSheet() async {
    final rules = await _db.getCategoryRules();
    if (!mounted) return;
    final result = await showQuickLogSheet(
      context,
      learnedRules: rules.userOwned,
      modelGeneratedRules: rules.modelGenerated,
    );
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

  Future<void> _openTransaction(TransactionItem transaction) async {
    final result = await showTransactionDetailsSheet(context, transaction);
    if (!mounted || result == null) return;
    await _reload();
    if (!mounted) return;
    if (result == TransactionDetailsResult.saved) {
      _syncTelemetry();
      _showMessage('Transaction saved.');
      return;
    }
    _showMessage('Transaction deleted.', action: SnackBarAction(
      label: 'Undo',
      onPressed: () async {
        try {
          await _db.insertTransaction(transaction);
          await _reload();
          if (mounted) _showMessage('Transaction restored.');
        } on Exception {
          if (mounted) _showMessage('Could not restore the transaction.');
        }
      },
    ));
  }

  Future<void> _resolveDuplicate(TransactionItem item, {required bool keep}) async {
    final id = item.id!;
    if (_resolvingDuplicates.contains(id)) return;
    if (!keep) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Delete possible duplicate?'),
          content: const Text('This transaction will be deleted.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() => _resolvingDuplicates.add(id));
    try {
      if (keep) {
        await _db.keepPossibleDuplicate(id);
      } else {
        await _db.deletePossibleDuplicate(id);
      }
      await _reload();
    } on DuplicateCandidateUnavailableException {
      _showDuplicateResolutionError();
    } on DatabaseException {
      _showDuplicateResolutionError();
    } finally {
      if (mounted) setState(() => _resolvingDuplicates.remove(id));
    }
  }

  void _showDuplicateResolutionError() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not update this transaction. Please try again.')),
    );
  }

  Widget _buildDashboard() {
    final monthlyExp = _netExpense(monthlyOnly: true);
    final yearlyExp = _netExpense(monthlyOnly: false);
    final monthlySav = _monthlySavings();
    final reviewItems = _items.where((t) => t.needsReview || t.possibleDuplicate).toList();
    final displayItems = _reviewOnly ? reviewItems : _items;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        _TargetCard(title: 'Monthly Expense Target', value: monthlyExp, limit: _monthlyLimit, inr: _inr, showRemaining: true),
        const SizedBox(height: 8),
        _TargetCard(title: 'Yearly Expense Target', value: yearlyExp, limit: _yearlyLimit, inr: _inr),
        const SizedBox(height: 8),
        Card(
          color: const Color(0xFFECFDF5),
          child: ListTile(
            title: const Text('Monthly Savings & SIPs', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: const Text('Tracked separately from expense targets'),
            trailing: Text(_inr.format(monthlySav), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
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
              onSelected: (v) => setState(() => _reviewOnly = v),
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
          ...displayItems.map((tx) => Card(
                child: Column(children: [
                ListTile(
                  title: Text(tx.merchant, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    '${tx.finalCategory} · ${tx.type.name.toUpperCase()}'
                    '${tx.needsReview ? ' · Review category' : ''}'
                    '${tx.possibleDuplicate ? ' · Possible duplicate (excluded from totals)' : ''}',
                  ),
                  onTap: () => _openTransaction(tx),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${tx.type == TransactionType.refund ? '+' : ''}${_inr.format(tx.amount)}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                ),
                if (tx.possibleDuplicate)
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    TextButton(
                      onPressed: _resolvingDuplicates.contains(tx.id) ? null : () => _resolveDuplicate(tx, keep: true),
                      child: const Text('Keep'),
                    ),
                    TextButton(
                      onPressed: _resolvingDuplicates.contains(tx.id) ? null : () => _resolveDuplicate(tx, keep: false),
                      child: const Text('Delete'),
                    ),
                  ]),
                ]),
              )),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      _buildDashboard(),
      ReportsScreen(transactions: _items, monthlyLimit: _monthlyLimit, onRefresh: _reload),
      ImportScreen(onImported: _reload),
      SettingsScreen(
        monthlyLimit: _monthlyLimit,
        yearlyLimit: _yearlyLimit,
        telemetryEnabled: _telemetryEnabled,
        telemetryRecipient: TelemetryConfig.endpoint?.host,
        onTelemetryChanged: _setTelemetryEnabled,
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
      body: screens[_tabIndex],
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
  final double value;
  final double limit;
  final NumberFormat inr;
  final bool showRemaining;

  const _TargetCard({required this.title, required this.value, required this.limit, required this.inr, this.showRemaining = false});

  @override
  Widget build(BuildContext context) {
    final pct = limit > 0 ? (value / limit).clamp(0.0, 1.0) : 0.0;
    final theme = Theme.of(context);
    final color = value > limit ? theme.colorScheme.error : (pct >= 0.8 ? Colors.amber[800] : theme.colorScheme.primary);
    final remaining = limit - value;
    final budgetStatus = remaining < 0
        ? '${inr.format(-remaining)} over budget'
        : '${inr.format(remaining)} left this month';
    return Card(
      color: showRemaining
          ? (remaining < 0 ? theme.colorScheme.errorContainer : theme.colorScheme.primaryContainer)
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
                  color: remaining < 0
                      ? theme.colorScheme.onErrorContainer
                      : theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ],
            const SizedBox(height: 4),
            Text('${inr.format(value)} / ${inr.format(limit)}', style: theme.textTheme.bodyMedium),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: pct, color: color, minHeight: 8, borderRadius: BorderRadius.circular(4), semanticsLabel: title),
          ],
        ),
      ),
    );
  }
}
