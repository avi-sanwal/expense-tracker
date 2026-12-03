import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/ledger_repository.dart'
    show DuplicateReview, LedgerCategory, RefundLink, TransferLink;
import '../../models/inr_paise_parser.dart';
import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_payment_split.dart';
import '../../modules/ai_advisor/ai_advisor_service.dart';
import '../../modules/ai_advisor/offline_model_service.dart';
import '../../modules/categories/built_in_category_catalog.dart';
import '../../modules/reports/ledger_spending_report.dart';
import '../../modules/reports/category_report_projection.dart';
import '../format_ledger_money.dart';
import '../widgets/savings_report_view.dart';

class ReportsScreen extends StatefulWidget {
  final List<LedgerEntry> entries;
  final List<Account> accounts;
  final Map<String, String> savingsCounterparties;
  final List<LedgerCategory> categories;
  final List<DuplicateReview> duplicateReviews;
  final List<TransferLink> transferLinks;
  final List<RefundLink> refundLinks;
  final Map<String, LedgerPaymentSplit> paymentSplitsByEntryId;
  final double monthlyLimit;
  final VoidCallback onRefresh;
  final OfflineModelService? offlineModel;

  const ReportsScreen({
    super.key,
    required this.entries,
    this.accounts = const [],
    this.savingsCounterparties = const {},
    required this.categories,
    required this.duplicateReviews,
    required this.transferLinks,
    this.refundLinks = const [],
    this.paymentSplitsByEntryId = const {},
    required this.monthlyLimit,
    required this.onRefresh,
    this.offlineModel,
  });

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

enum _AdvicePhase { idle, preparing, preview, sending }

class _ReportsScreenState extends State<ReportsScreen> {
  static const _inrPaise = (currencyCode: 'INR', currencyPrecision: 2);
  static const List<Color> _palette = [
    Color(0xFF059669),
    Color(0xFF0284C7),
    Color(0xFFD97706),
    Color(0xFF7C3AED),
    Color(0xFFDB2777),
    Color(0xFF0F172A),
    Color(0xFF0D9488),
    Color(0xFF64748B),
  ];

  DateTime? _selectedMonth;
  (CategoryReportGroupKind, String)? _selectedGroup;
  String? _selectedCategoryId;
  bool _hasSelectedCategory = false;
  LedgerReportCurrency? _selectedCurrency;
  String? _aiAdvice;
  _AdvicePhase _advicePhase = _AdvicePhase.idle;
  int _adviceSnapshotVersion = 0;
  AiProvider _provider = AiProvider.gemini;
  String? _offlineAdvice;
  String? _offlineError;
  bool _loadingOffline = false;
  bool _loadingCategories = true;
  String? _categoryLoadError;
  Map<String, BuiltInCategory> _categoriesById = const {};

  OfflineModelService get _offlineModel =>
      widget.offlineModel ?? OfflineModelService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCategoryCatalog());
  }

  @override
  void didUpdateWidget(covariant ReportsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entries != widget.entries ||
        oldWidget.duplicateReviews != widget.duplicateReviews ||
        oldWidget.transferLinks != widget.transferLinks ||
        oldWidget.refundLinks != widget.refundLinks ||
        oldWidget.paymentSplitsByEntryId != widget.paymentSplitsByEntryId ||
        oldWidget.monthlyLimit != widget.monthlyLimit) {
      _adviceSnapshotVersion++;
    }
  }

  Future<void> _loadCategoryCatalog() async {
    setState(() {
      _loadingCategories = true;
      _categoryLoadError = null;
    });
    try {
      final catalog = await BuiltInCategoryCatalog.loadFromAsset();
      if (!mounted) return;
      setState(() {
        _categoriesById = {
          for (final category in catalog.categories)
            category.uuid: category,
        };
        _loadingCategories = false;
      });
    } on FlutterError {
      if (!mounted) return;
      setState(() {
        _categoryLoadError = 'Could not load category names. Try again.';
        _loadingCategories = false;
      });
    } on Exception {
      if (!mounted) return;
      setState(() {
        _categoryLoadError = 'Could not load category names. Try again.';
        _loadingCategories = false;
      });
    }
  }

  int? get _monthlyTargetPaise {
    final parsed = parseRupeesToPaise(widget.monthlyLimit.toString());
    if (parsed == null || parsed <= 0) return null;
    return parsed;
  }

  DateTime get _currentMonth {
    final now = DateTime.now();
    return DateTime(now.year, now.month);
  }

  LedgerSpendingReport _reportForMonth(DateTime month) =>
      LedgerSpendingReport.forPeriod(
        widget.entries,
        startDate: DateTime(month.year, month.month),
        endDateExclusive: DateTime(month.year, month.month + 1),
        duplicateReviews: widget.duplicateReviews,
        transferLinks: widget.transferLinks,
        refundLinks: widget.refundLinks,
        paymentSplitsByEntryId: widget.paymentSplitsByEntryId,
      );

  DateTime? _monthForEntry(LedgerEntry entry) {
    final reportDay = ledgerReportingDay(entry);
    if (reportDay == null) return null;
    return DateTime(reportDay.year, reportDay.month);
  }

  String _publicCategoryLabel(String? categoryId) {
    if (categoryId == null) return 'Uncategorized';
    return _categoriesById[categoryId]?.primaryLabel ?? 'Other';
  }

  String _currencyLabel(LedgerReportCurrency currency) {
    if (currency == _inrPaise) return 'INR';
    return '${currency.currencyCode} · ${currency.currencyPrecision} decimals';
  }

  String _formatAmount(BigInt amount, LedgerReportCurrency currency) =>
      formatLedgerMinorUnits(amount, currency);

  String _comparisonText(
    BigInt current,
    BigInt previous,
    String previousMonth,
    LedgerReportCurrency currency,
  ) {
    final difference = current - previous;
    if (difference == BigInt.zero) {
      return 'Same confirmed expenses as $previousMonth';
    }
    final direction = difference.isNegative ? 'less' : 'more';
    return '${_formatAmount(difference.abs(), currency)} $direction than '
        '$previousMonth';
  }

  String _targetStatus(BigInt currentMinorUnits) {
    final targetPaise = _monthlyTargetPaise;
    if (targetPaise == null) return 'No expense target set';
    final difference = BigInt.from(targetPaise) - currentMinorUnits;
    if (difference.isNegative) {
      return '${_formatAmount(difference.abs(), _inrPaise)} over the expense target';
    }
    return '${_formatAmount(difference, _inrPaise)} remaining under the expense target';
  }

  Map<String, BigInt> _categoryTotalsForSharing(LedgerExpenseTotals totals) {
    final result = <String, BigInt>{};
    for (final entry in totals.categoryTotals.entries) {
      final label = _publicCategoryLabel(entry.key);
      result.update(label, (value) => value + entry.value,
          ifAbsent: () => entry.value);
    }
    return result;
  }

  Map<LedgerReportCurrency, BigInt> _expensesByCurrency(
    LedgerSpendingReport report,
  ) => {
    for (final entry in report.expensesByCurrency.entries)
      entry.key: entry.value.totalMinorUnits,
  };

  Map<LedgerReportCurrency, Map<String, BigInt>> _categoriesByCurrency(
    LedgerSpendingReport report,
  ) => {
    for (final entry in report.expensesByCurrency.entries)
      entry.key: _categoryTotalsForSharing(entry.value),
  };

  Future<void> _askAiAdvisor() async {
    final month = _currentMonth;
    final report = _reportForMonth(month);
    final provider = _provider;
    final snapshotVersion = _adviceSnapshotVersion;
    setState(() => _advicePhase = _AdvicePhase.preparing);
    try {
      final prepared = await AiAdvisorService.prepareSpendingSuggestions(
        provider: provider,
        monthlyExpensesByCurrency: _expensesByCurrency(report),
        categoryTotalsByCurrency: _categoriesByCurrency(report),
        monthlyTargetPaise: _monthlyTargetPaise == null
            ? null : BigInt.from(_monthlyTargetPaise!),
      );
      if (!mounted) return;
      if (snapshotVersion != _adviceSnapshotVersion) {
        setState(() => _aiAdvice = 'The report changed. Please review a new preview.');
        return;
      }
      setState(() => _advicePhase = _AdvicePhase.preview);
      final send = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Send ${DateFormat.yMMMM().format(month)} to ${prepared.provider == AiProvider.gemini ? 'Gemini' : 'OpenAI'}?'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(child: SelectableText(prepared.prompt)),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Send')),
          ],
        ),
      );
      if (send != true || !mounted) return;
      if (snapshotVersion != _adviceSnapshotVersion) {
        setState(() => _aiAdvice = 'The report changed. Please review a new preview.');
        return;
      }
      setState(() => _advicePhase = _AdvicePhase.sending);
      final advice = await AiAdvisorService.sendPreparedSpendingSuggestions(prepared: prepared);
      if (mounted && snapshotVersion == _adviceSnapshotVersion) {
        setState(() => _aiAdvice = advice);
      }
    } on FormatException {
      if (mounted) setState(() => _aiAdvice = 'Could not prepare spending advice. Try again.');
    } on PlatformException {
      if (mounted) setState(() => _aiAdvice = 'Could not access the provider key. Try again.');
    } finally {
      if (mounted) setState(() => _advicePhase = _AdvicePhase.idle);
    }
  }

  String _offlinePrompt(LedgerSpendingReport report, String period) {
    final currencies = report.expensesByCurrency.keys.toList()
      ..sort(_compareCurrency);
    final expenseLines = <String>[];
    final categoryLines = <String>[];
    for (final currency in currencies) {
      final group = report.expensesByCurrency[currency]!;
      expenseLines.add(
        '${_currencyLabel(currency)}: '
        '${_formatAmount(group.totalMinorUnits, currency)}',
      );
      for (final entry in _categoryTotalsForSharing(group).entries) {
        if (entry.value == BigInt.zero) continue;
        categoryLines.add(
          '${_currencyLabel(currency)} / ${entry.key}: '
          '${_formatAmount(entry.value, currency)}',
        );
      }
    }

    final target = _monthlyTargetPaise;
    final inrExpenses = report.expensesByCurrency[_inrPaise]?.totalMinorUnits;
    final targetLines = <String>[];
    if (target != null) {
      targetLines.add('INR expense target: '
          '${_formatAmount(BigInt.from(target), _inrPaise)}');
      if (inrExpenses != null) {
        targetLines.add('Target status: ${_targetStatus(inrExpenses)}');
      }
    }

    return '''Write three short, distinct expense tips for the report below. Use only the given facts and do not infer missing amounts, categories, or periods.
Period: $period
Confirmed expenses:
${expenseLines.isEmpty ? 'No confirmed expenses recorded' : expenseLines.join('\n')}
${targetLines.join('\n')}
Confirmed expense categories:
${categoryLines.isEmpty ? 'No confirmed expense categories recorded' : categoryLines.join('\n')}''';
  }

  Future<void> _askOfflineAdvisor(
    LedgerSpendingReport report,
    String period,
  ) async {
    setState(() {
      _loadingOffline = true;
      _offlineAdvice = null;
      _offlineError = null;
    });
    try {
      final advice = await _offlineModel.generate(
        _offlinePrompt(report, period),
        maxTokens: 160,
      );
      if (advice.trim().isEmpty) {
        throw const FormatException('Empty offline advice');
      }
      if (mounted) setState(() => _offlineAdvice = advice.trim());
    } on Exception {
      if (mounted) {
        setState(() => _offlineError = 'Could not generate offline tips. Try again.');
      }
    } finally {
      if (mounted) setState(() => _loadingOffline = false);
    }
  }

  static int _compareCurrency(
    LedgerReportCurrency first,
    LedgerReportCurrency second,
  ) {
    final codeOrder = first.currencyCode.compareTo(second.currencyCode);
    return codeOrder != 0
        ? codeOrder
        : first.currencyPrecision.compareTo(second.currencyPrecision);
  }

  Map<(CategoryReportGroupKind, String), String> _groupNames(
    Iterable<CategoryReportGroup> groups,
  ) {
    final ordered = groups.toList()..sort((a, b) {
      final kind = (a.kind == CategoryReportGroupKind.label ? 1 : 0)
          .compareTo(b.kind == CategoryReportGroupKind.label ? 1 : 0);
      if (kind != 0) return kind;
      final label = a.label.compareTo(b.label);
      return label != 0 ? label : a.kind.index.compareTo(b.kind.index);
    });
    final names = <(CategoryReportGroupKind, String), String>{};
    final used = <String>{};
    for (final group in ordered) {
      var name = group.label;
      if (group.kind == CategoryReportGroupKind.label &&
          (name == 'Uncategorized' || name == 'Category unavailable')) {
        name = '$name (reporting label)';
      }
      while (used.contains(name)) {
        name = '$name (reporting label)';
      }
      used.add(name);
      names[(group.kind, group.label)] = name;
    }
    return names;
  }

  String _categoryDisplayName(CategoryReportCategory category, List<CategoryReportCategory> peers) {
    final status = category.isBuiltIn == null ? '' : category.isBuiltIn! ? ' (Built-in)' : ' (Private)';
    final duplicates = peers.where((other) =>
        other.name == category.name && other.isBuiltIn == category.isBuiltIn).toList();
    if (duplicates.length < 2 || category.id == null) return '${category.name}$status';
    String suffix(String id) => id.length <= 4 ? id : id.substring(id.length - 4);
    final shortId = suffix(category.id!);
    final collision = duplicates.where((other) => other.id != null && suffix(other.id!) == shortId).length > 1;
    return '${category.name}$status (ID ${collision ? category.id : shortId})';
  }

  int _compareGroups(CategoryReportGroup a, CategoryReportGroup b) {
    final total = b.minorUnits.compareTo(a.minorUnits);
    if (total != 0) return total;
    final label = a.label.compareTo(b.label);
    return label != 0 ? label : a.kind.index.compareTo(b.kind.index);
  }

  int _compareCategories(CategoryReportCategory a, CategoryReportCategory b) {
    final total = b.minorUnits.compareTo(a.minorUnits);
    if (total != 0) return total;
    final name = a.name.compareTo(b.name);
    return name != 0 ? name : (a.id ?? '').compareTo(b.id ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final monthFormat = DateFormat.yMMMM();
    final dateFormat = DateFormat.yMMMd();
    final currentMonth = _currentMonth;
    final month = _selectedMonth ?? currentMonth;
    final lastDay = DateTime(month.year, month.month + 1, 0);
    final previousMonth = DateTime(month.year, month.month - 1);
    final previousMonthLabel = monthFormat.format(previousMonth);
    final months = <DateTime>{
      currentMonth,
      previousMonth,
      month,
      for (final entry in widget.entries)
        if (_monthForEntry(entry) case final entryMonth?) entryMonth,
    }.toList()
      ..sort((first, second) => second.compareTo(first));
    final report = _reportForMonth(month);
    final previous = _reportForMonth(previousMonth);
    final currencies = <LedgerReportCurrency>{
      ...report.expensesByCurrency.keys,
      ...previous.expensesByCurrency.keys,
    }.toList()
      ..sort(_compareCurrency);
    final projections = {
      for (final entry in report.expensesByCurrency.entries)
        entry.key: CategoryReportProjection(entry.value, widget.categories),
    };
    final selectedGroups = projections[_selectedCurrency]?.groups.where(
      (group) => (group.kind, group.label) == _selectedGroup,
    );
    final selectedGroup = selectedGroups == null || selectedGroups.isEmpty ? null : selectedGroups.single;
    final selectedCategories = selectedGroup?.categories.where((category) => category.id == _selectedCategoryId);
    final selectedCategory = !_hasSelectedCategory || selectedCategories == null || selectedCategories.isEmpty
        ? null : selectedCategories.single;
    final drillDownItems = selectedCategory?.entries ?? const <LedgerReportedExpense>[];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<DateTime>(
                key: ValueKey(month),
                initialValue: month,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Report month'),
                items: [
                  for (final option in months)
                    DropdownMenuItem(
                      value: option,
                      child: Text(option == currentMonth
                          ? 'This month'
                          : monthFormat.format(option)),
                    ),
                ],
                onChanged: _loadingOffline
                    ? null
                    : (value) => setState(() {
                        _selectedMonth = value == currentMonth ? null : value;
                        _selectedGroup = null;
                        _selectedCategoryId = null;
                        _hasSelectedCategory = false;
                        _selectedCurrency = null;
                        _offlineAdvice = null;
                        _offlineError = null;
                        _aiAdvice = null;
                      }),
              ),
            ),
            IconButton(
              tooltip: 'Refresh report',
              onPressed: widget.onRefresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('${dateFormat.format(month)} - ${dateFormat.format(lastDay)}'),
        if (_categoryLoadError case final error?) ...[
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              title: Text(error),
              trailing: IconButton(
                tooltip: 'Retry loading categories',
                onPressed: _loadingCategories ? null : _loadCategoryCatalog,
                icon: const Icon(Icons.refresh),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (currencies.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('No confirmed expenses in this month.')),
            ),
          )
        else
          for (final currency in currencies)
            _buildCurrencyReport(
              currency: currency,
              current: report.expensesByCurrency[currency],
              projection: projections[currency],
              previous: previous.expensesByCurrency[currency],
              previousMonthLabel: previousMonthLabel,
            ),
        if (selectedGroup != null) ...[
          const SizedBox(height: 16),
          Text('Categories: ${_groupNames(projections[_selectedCurrency]!.groups)[(selectedGroup.kind, selectedGroup.label)]}'),
          Wrap(children: [
            for (final category in (selectedGroup.categories.toList()..sort(_compareCategories)))
              ChoiceChip(
                key: ValueKey('report-category-${category.id ?? 'uncategorized'}'),
                label: Text('${_categoryDisplayName(category, selectedGroup.categories)}: ${_formatAmount(category.minorUnits, _selectedCurrency!)}'),
                selected: _hasSelectedCategory && _selectedCategoryId == category.id,
                onSelected: (_) => setState(() {
                  _hasSelectedCategory = true;
                  _selectedCategoryId = category.id;
                }),
              ),
          ]),
        ],
        if (selectedCategory != null) ...[
          const SizedBox(height: 16),
          Text(
            'Details: ${_categoryDisplayName(selectedCategory, selectedGroup!.categories)} (${drillDownItems.length})',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          for (final expense in drillDownItems)
            _buildExpenseDetail(expense, dateFormat),
        ],
        const SizedBox(height: 20),
        SavingsReportView(
          month: month,
          entries: widget.entries,
          accounts: widget.accounts,
          confirmedCounterparties: widget.savingsCounterparties,
          transferLinks: widget.transferLinks,
          duplicateReviews: widget.duplicateReviews,
          paymentSplitsByEntryId: widget.paymentSplitsByEntryId,
        ),
        const SizedBox(height: 20),
        ListenableBuilder(
          listenable: _offlineModel,
          builder: (context, _) {
            if (!_offlineModel.enabled) return const SizedBox.shrink();
            return _buildOfflineAdvisor(report, monthFormat.format(month));
          },
        ),
        _buildAiAdvisor(),
      ],
    );
  }

  Widget _buildCurrencyReport({
    required LedgerReportCurrency currency,
    required LedgerExpenseTotals? current,
    required CategoryReportProjection? projection,
    required LedgerExpenseTotals? previous,
    required String previousMonthLabel,
  }) {
    final currentAmount = current?.totalMinorUnits ?? BigInt.zero;
    final previousAmount = previous?.totalMinorUnits ?? BigInt.zero;
    final categories = (projection?.groups.toList() ?? <CategoryReportGroup>[])..sort(_compareGroups);
    final groupNames = _groupNames(categories);
    final chartCategories = categories
        .where((entry) => entry.minorUnits > BigInt.zero)
        .toList();
    final positiveChartTotal = chartCategories.fold(
      BigInt.zero,
      (total, entry) => total + entry.minorUnits,
    );
    final selectedCurrency = _selectedCurrency == currency;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: ListTile(
            title: Text('Confirmed expenses · ${_currencyLabel(currency)}'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _formatAmount(currentAmount, currency),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Text(_comparisonText(
                  currentAmount,
                  previousAmount,
                  previousMonthLabel,
                  currency,
                )),
                Text('$previousMonthLabel confirmed expenses: '
                    '${_formatAmount(previousAmount, currency)}'),
                if (currency == _inrPaise)
                  Text('Expense target: ${_targetStatus(currentAmount)}'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Confirmed expense categories · ${_currencyLabel(currency)}',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        if (chartCategories.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(categories.isEmpty
                  ? 'No confirmed expenses in this month.'
                  : 'No positive category totals in this month.')),
            ),
          )
        else ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                height: 220,
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 2,
                    centerSpaceRadius: 42,
                    sections: [
                      for (final entry in chartCategories.indexed)
                        PieChartSectionData(
                          value: _chartWeight(
                            entry.$2.minorUnits,
                            positiveChartTotal,
                          ),
                          color: _palette[entry.$1 % _palette.length],
                          radius: _selectedGroup == (entry.$2.kind, entry.$2.label) &&
                                  selectedCurrency
                              ? 64
                              : 54,
                          title: '',
                          titleStyle: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text('Chart shows positive net totals.'),
        ],
        if (chartCategories.isEmpty) const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: categories.map((entry) {
            final selected =
                _selectedGroup == (entry.kind, entry.label) && selectedCurrency;
            final chartIndex = chartCategories.indexOf(entry);
            return ChoiceChip(
              avatar: chartIndex < 0 ? null : CircleAvatar(
                key: ValueKey('report-chart-marker-${entry.kind.name}-${entry.label}'),
                backgroundColor: _palette[chartIndex % _palette.length],
              ),
              label: Text(
                '${groupNames[(entry.kind, entry.label)]}: ${_formatAmount(entry.minorUnits, currency)}',
              ),
              selected: selected,
              onSelected: (_) => setState(() {
                _selectedGroup = selected ? null : (entry.kind, entry.label);
                _selectedCurrency = selected ? null : currency;
                _selectedCategoryId = null;
                _hasSelectedCategory = false;
              }),
            );
          }).toList(),
        ),
      ],
    );
  }

  double _chartWeight(BigInt value, BigInt total) {
    final scaled = value * BigInt.from(10000) ~/ total;
    return (scaled == BigInt.zero ? BigInt.one : scaled).toDouble();
  }

  Widget _buildExpenseDetail(
    LedgerReportedExpense expense,
    DateFormat dateFormat,
  ) {
    final entry = expense.entry;
    final isRefund = entry.userSelectedTreatment == LedgerEntryTreatment.refund;
    final observation = entry.observation;
    final displayDate = ledgerReportingDay(entry)!;
    final amount = entry.confirmedAmount ?? observation.amount!;
    final currency = (
      currencyCode: amount.currencyCode,
      currencyPrecision: amount.currencyPrecision,
    );
    final componentLabel = switch (expense.componentKind) {
      LedgerPaymentComponentKind.interest => 'Interest',
      LedgerPaymentComponentKind.fee => 'Fees',
      LedgerPaymentComponentKind.principal => 'Principal',
      null => null,
    };
    return Card(
      child: ListTile(
        title: Text(observation.merchantLabel ??
            (isRefund ? 'Unlabeled refund' : 'Unlabeled expense')),
        subtitle: Text([
          dateFormat.format(displayDate),
          if (isRefund) 'Refund',
          if (componentLabel != null) componentLabel,
        ].join(' · ')),
        trailing: Text(
          _formatAmount(expense.minorUnits, currency),
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _buildOfflineAdvisor(LedgerSpendingReport report, String period) =>
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Offline spending advisor',
                  style: Theme.of(context).textTheme.titleMedium),
              Text('Uses the $period report on this device.'),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: !_offlineModel.ready ||
                        _offlineModel.busy ||
                        _loadingOffline
                    ? null
                    : () => _askOfflineAdvisor(report, period),
                icon: const Icon(Icons.auto_awesome),
                label: Text(
                  _loadingOffline ? 'Writing tips...' : 'Get offline tips',
                ),
              ),
              if (!_offlineModel.ready)
                const Text('See Settings for the model download status.'),
              if (_offlineError case final error?)
                Semantics(liveRegion: true, child: Text(error)),
              if (_offlineAdvice case final advice?)
                Semantics(liveRegion: true, child: Text(advice)),
            ],
          ),
        ),
      );

  Widget _buildAiAdvisor() => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'AI Spending Advisor (Optional)',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                  ),
                  DropdownButton<AiProvider>(
                    value: _provider,
                    onChanged: (value) => setState(
                      () => _provider = value ?? AiProvider.gemini,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: AiProvider.gemini,
                        child: Text('Gemini'),
                      ),
                      DropdownMenuItem(
                        value: AiProvider.openai,
                        child: Text('OpenAI'),
                      ),
                    ],
                  ),
                ],
              ),
              const Text(
                'Shows a preview of this month’s confirmed expense totals by currency and '
                'public category, plus the INR expense target, to the selected provider.',
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _advicePhase != _AdvicePhase.idle ||
                        _loadingCategories ||
                        _categoryLoadError != null
                    ? null
                    : _askAiAdvisor,
                icon: const Icon(Icons.auto_awesome),
                label: Text(switch (_advicePhase) {
                  _AdvicePhase.idle => 'Get AI Suggestions',
                  _AdvicePhase.preparing => 'Preparing preview...',
                  _AdvicePhase.preview => 'Review preview',
                  _AdvicePhase.sending => 'Analyzing...',
                }),
              ),
              if (_aiAdvice != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(_aiAdvice!, style: const TextStyle(fontSize: 13)),
                ),
              ],
            ],
          ),
        ),
      );
}

