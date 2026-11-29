import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/transaction_item.dart';
import '../../modules/ai_advisor/ai_advisor_service.dart';
import '../../modules/reports/monthly_spending_report.dart';

class ReportsScreen extends StatefulWidget {
  final List<TransactionItem> transactions;
  final double monthlyLimit;
  final VoidCallback onRefresh;

  const ReportsScreen({
    super.key,
    required this.transactions,
    required this.monthlyLimit,
    required this.onRefresh,
  });

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  final _inr = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  )..minimumFractionDigits = 0;
  DateTime? _selectedMonth;
  String? _selectedCategory;
  String? _aiAdvice;
  bool _loadingAi = false;
  AiProvider _provider = AiProvider.gemini;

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

  String _comparisonText(double difference, String previousMonth) {
    final formattedDifference = _inr.format(difference.abs());
    if (formattedDifference == _inr.format(0)) {
      return 'Same net spending as $previousMonth';
    }
    final direction = difference > 0 ? 'more' : 'less';
    return '$formattedDifference $direction than $previousMonth';
  }

  Future<void> _askAiAdvisor() async {
    setState(() => _loadingAi = true);
    final report = MonthlySpendingReport.forMonth(
      widget.transactions,
      DateTime.now(),
    );

    final advice = await AiAdvisorService.getSpendingSuggestions(
      provider: _provider,
      categoryTotals: {
        for (final entry in report.categoryTotals.entries)
          if (entry.value > 0) entry.key: entry.value,
      },
      monthlySpent: report.netSpending,
      monthlyLimit: widget.monthlyLimit,
      monthlySavings: report.savings,
    );

    if (!mounted) return;
    setState(() {
      _aiAdvice = advice;
      _loadingAi = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final monthFormat = DateFormat.yMMMM();
    final dateFormat = DateFormat.yMMMd();
    final currentMonth = MonthlySpendingReport.monthOf(DateTime.now());
    final month = _selectedMonth ?? currentMonth;
    final lastDay = DateTime(month.year, month.month + 1, 0);
    final previousMonth = DateTime(month.year, month.month - 1);
    final previousMonthLabel = monthFormat.format(previousMonth);
    final months = {
      currentMonth,
      DateTime(currentMonth.year, currentMonth.month - 1),
      month,
      for (final transaction in widget.transactions)
        if (!transaction.possibleDuplicate)
          MonthlySpendingReport.monthOf(transaction.timestamp),
    }.toList()..sort((a, b) => b.compareTo(a));
    final report = MonthlySpendingReport.forMonth(widget.transactions, month);
    final previous = MonthlySpendingReport.forMonth(
      widget.transactions,
      previousMonth,
    );
    final entries = report.categoryTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final chartEntries = entries.where((entry) => entry.value > 0).toList();
    final drillDownItems = report.expenses
        .where((transaction) => transaction.finalCategory == _selectedCategory)
        .toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<DateTime>(
          key: ValueKey(month),
          initialValue: month,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Report month'),
          items: [
            for (final option in months)
              DropdownMenuItem(
                value: option,
                child: Text(
                  option == currentMonth ? 'This month' : monthFormat.format(option),
                ),
              ),
          ],
          onChanged: (value) => setState(() {
            _selectedMonth = value == currentMonth ? null : value;
            _selectedCategory = null;
          }),
        ),
        const SizedBox(height: 8),
        Text('${dateFormat.format(month)} - ${dateFormat.format(lastDay)}'),
        const SizedBox(height: 12),
        Card(
          child: ListTile(
            title: const Text('Net spending'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _inr.format(report.netSpending),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Text(_comparisonText(
                  report.netSpending - previous.netSpending,
                  previousMonthLabel,
                )),
                Text('$previousMonthLabel net spending: '
                    '${_inr.format(previous.netSpending)}'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text('Category Breakdown', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        if (chartEntries.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(entries.isEmpty
                    ? 'No spending transactions in this month.'
                    : 'No categories have positive net spending in this month.'),
              ),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                height: 220,
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 2,
                    centerSpaceRadius: 42,
                    sections: List.generate(chartEntries.length, (i) {
                      final e = chartEntries[i];
                      final selected = _selectedCategory == e.key;
                      return PieChartSectionData(
                        value: e.value,
                        color: _palette[i % _palette.length],
                        radius: selected ? 64 : 54,
                        title: e.key.split(' ').first,
                        titleStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                      );
                    }),
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: entries.map((e) {
            final selected = _selectedCategory == e.key;
            return ChoiceChip(
              label: Text('${e.key}: ${_inr.format(e.value)}'),
              selected: selected,
              onSelected: (_) => setState(() => _selectedCategory = selected ? null : e.key),
            );
          }).toList(),
        ),
        if (drillDownItems.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Drill-Down: $_selectedCategory (${drillDownItems.length})',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          for (final transaction in drillDownItems)
            Card(
              child: ListTile(
                title: Text(transaction.merchant),
                subtitle: Text(
                  '${dateFormat.format(transaction.timestamp.toLocal())}'
                  '${transaction.type == TransactionType.refund ? ' · Refund' : ''}',
                ),
                trailing: Text(
                  _inr.format(transaction.type == TransactionType.refund
                      ? -transaction.amount
                      : transaction.amount),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
        ],
        const SizedBox(height: 20),
        Card(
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
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                    ),
                    DropdownButton<AiProvider>(
                      value: _provider,
                      onChanged: (v) => setState(() => _provider = v ?? AiProvider.gemini),
                      items: const [
                        DropdownMenuItem(value: AiProvider.gemini, child: Text('Gemini')),
                        DropdownMenuItem(value: AiProvider.openai, child: Text('OpenAI')),
                      ],
                    ),
                  ],
                ),
                const Text(
                  'Sends this month’s spending and savings totals, category totals, '
                  'and the monthly budget target to the selected provider.',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _loadingAi ? null : _askAiAdvisor,
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(_loadingAi ? 'Analyzing...' : 'Get AI Suggestions'),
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
        ),
      ],
    );
  }
}
