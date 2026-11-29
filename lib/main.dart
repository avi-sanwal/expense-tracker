import 'dart:async';
import 'dart:ui';
import 'core/logging/app_logger.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;
import 'core/db/app_database.dart';
import 'models/transaction_item.dart';
import 'modules/categorisation/heuristic_categoriser.dart';
import 'modules/ingestion/alert_parser.dart';
import 'ui/screens/import_screen.dart';
import 'ui/screens/reports_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/widgets/non_invasive_ad_banner.dart';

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
      home: const AppShell(),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _db = AppDatabase.instance;
  final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);

  int _tabIndex = 0;
  List<TransactionItem> _items = [];
  Map<String, String> _learnedRules = {};
  double _monthlyLimit = 25000;
  double _yearlyLimit = 300000;
  int _analyticsCount = 0;
  bool _reviewOnly = false;
  final Set<int> _resolvingDuplicates = {};
  StreamSubscription<String>? _notifSub;

  @override
  void initState() {
    super.initState();
    _reload();
    _notifSub = AlertParser.liveNotificationStream.listen((raw) async {
      await AlertParser.processAndSave(raw, source: 'notification');
      _reload();
    });
  }

  @override
  void dispose() {
    _notifSub?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    final items = await _db.getAllTransactions();
    final rules = await _db.getLearnedRules();
    final targets = await _db.getTargets();
    final qCount = (await _db.getQueuedAnalytics()).length;
    if (!mounted) return;
    setState(() {
      _items = items;
      _learnedRules = rules;
      _monthlyLimit = targets['monthly']!;
      _yearlyLimit = targets['yearly']!;
      _analyticsCount = qCount;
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

  void _openQuickLogSheet() {
    final alertCtrl = TextEditingController();
    final merchantCtrl = TextEditingController();
    final amtCtrl = TextEditingController();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Log Expense or Paste Alert', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            TextField(
              controller: alertCtrl,
              decoration: const InputDecoration(
                labelText: 'Paste SMS / Email Alert',
                hintText: 'e.g., Rs.459 debited towards HOTEL HIVE',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: () async {
                final msg = await AlertParser.processAndSave(alertCtrl.text, source: 'alert');
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                await _reload();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
              },
              child: const Text('Parse & Log Alert'),
            ),
            const Divider(height: 24),
            TextField(controller: merchantCtrl, decoration: const InputDecoration(labelText: 'Merchant / Description', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            TextField(controller: amtCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Amount (₹)', border: OutlineInputBorder())),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () async {
                final text = merchantCtrl.text.trim();
                final amt = double.tryParse(amtCtrl.text);
                if (text.isEmpty || amt == null || amt <= 0) return;

                final res = HeuristicCategoriser.categorize(text, _learnedRules);
                await _db.insertTransaction(
                  TransactionItem(
                    amount: amt,
                    type: res.type,
                    merchant: text,
                    source: 'manual',
                    timestamp: DateTime.now(),
                    autoCategory: res.category,
                    finalCategory: res.category,
                    needsReview: res.needsReview,
                  ),
                );
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                await _reload();
              },
              child: const Text('Save Manual Entry'),
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      alertCtrl.dispose();
      merchantCtrl.dispose();
      amtCtrl.dispose();
    });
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
    final displayItems = _reviewOnly ? _items.where((t) => t.needsReview || t.possibleDuplicate).toList() : _items;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _TargetCard(title: 'Monthly Expense Target', value: monthlyExp, limit: _monthlyLimit, inr: _inr),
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
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Recent Activity', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            FilterChip(
              label: const Text('Needs Review'),
              selected: _reviewOnly,
              onSelected: (v) => setState(() => _reviewOnly = v),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (displayItems.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('No matching entries yet. Tap + Log to add one.')),
          )
        else
          ...displayItems.map((tx) => Card(
                child: Column(children: [
                ListTile(
                  title: Text(tx.merchant, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${tx.finalCategory} · ${tx.type.name.toUpperCase()}${tx.needsReview ? ' · Review category' : ''}${tx.possibleDuplicate ? ' · Possible duplicate (excluded from totals)' : ''}'),
                  trailing: PopupMenuButton<String>(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${tx.type == TransactionType.refund ? '+' : ''}${_inr.format(tx.amount)}',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: tx.type == TransactionType.refund ? Colors.green[700] : null,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.edit_outlined, size: 16),
                      ],
                    ),
                    onSelected: (newCat) async {
                      final kw = HeuristicCategoriser.extractLocalKeyword(tx.merchant);
                      await _db.saveLearnedRule(kw, newCat);
                      await _db.updateTransactionCategory(
                        id: tx.id!,
                        newCategory: newCat,
                        autoCategory: tx.autoCategory,
                        scrubbedToken: HeuristicCategoriser.scrubForAnalytics(tx.merchant),
                      );
                      await _reload();
                    },
                    itemBuilder: (_) => HeuristicCategoriser.categories
                        .map((c) => PopupMenuItem(value: c, child: Text(c)))
                        .toList(),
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
        analyticsQueueCount: _analyticsCount,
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
      body: Column(
        children: [
          Expanded(child: screens[_tabIndex]),
          const NonInvasiveAdBanner(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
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

  const _TargetCard({required this.title, required this.value, required this.limit, required this.inr});

  @override
  Widget build(BuildContext context) {
    final pct = limit > 0 ? (value / limit).clamp(0.0, 1.0) : 0.0;
    final color = value > limit ? Colors.red : (pct >= 0.8 ? Colors.amber[700] : const Color(0xFF059669));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text('${inr.format(value)} / ${inr.format(limit)}', style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: pct, color: color, minHeight: 8, borderRadius: BorderRadius.circular(4)),
          ],
        ),
      ),
    );
  }
}
