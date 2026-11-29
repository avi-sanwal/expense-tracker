import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/transaction_item.dart';
import '../../modules/ai_advisor/ai_advisor_service.dart';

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
  final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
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

  Map<String, double> _categoryBreakdown(Iterable<TransactionItem> transactions) {
    final map = <String, double>{};
    for (final tx in transactions) {
      if (tx.possibleDuplicate || tx.type == TransactionType.transfer || tx.type == TransactionType.savings) continue;
      final delta = tx.type == TransactionType.refund ? -tx.amount : tx.amount;
      map[tx.finalCategory] = (map[tx.finalCategory] ?? 0) + delta;
    }
    map.removeWhere((_, v) => v <= 0);
    return map;
  }

  Future<void> _askAiAdvisor() async {
    setState(() => _loadingAi = true);
    final now = DateTime.now();
    final monthlyTransactions = widget.transactions.where((t) {
      final local = t.timestamp.toLocal();
      return !t.possibleDuplicate && local.year == now.year && local.month == now.month;
    }).toList();
    final monthlySpent = monthlyTransactions
        .where((t) => t.type != TransactionType.transfer && t.type != TransactionType.savings)
        .fold(0.0, (s, t) => t.type == TransactionType.refund ? s - t.amount : s + t.amount);

    final monthlySavings = monthlyTransactions
        .where((t) => t.type == TransactionType.savings)
        .fold(0.0, (s, t) => s + t.amount);

    final advice = await AiAdvisorService.getSpendingSuggestions(
      provider: _provider,
      categoryTotals: _categoryBreakdown(monthlyTransactions),
      monthlySpent: monthlySpent,
      monthlyLimit: widget.monthlyLimit,
      monthlySavings: monthlySavings,
    );

    if (!mounted) return;
    setState(() {
      _aiAdvice = advice;
      _loadingAi = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final breakdown = _categoryBreakdown(widget.transactions);
    final entries = breakdown.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final drillDownItems = _selectedCategory == null
        ? <TransactionItem>[]
        : widget.transactions.where((t) => !t.possibleDuplicate && t.finalCategory == _selectedCategory).toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Category Breakdown', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        if (entries.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('No expense data yet for charts.')),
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
                    sections: List.generate(entries.length, (i) {
                      final e = entries[i];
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
        if (_selectedCategory != null) ...[
          const SizedBox(height: 16),
          Text('Drill-Down: $_selectedCategory (${drillDownItems.length})',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ...drillDownItems.map((tx) => Card(
                child: ListTile(
                  title: Text(tx.merchant),
                  subtitle: Text(DateFormat('dd MMM yyyy').format(tx.timestamp)),
                  trailing: Text(_inr.format(tx.amount), style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              )),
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
                    const Text('AI Spending Advisor (Optional)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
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
                  'Sends only aggregated category totals & targets—never individual transactions.',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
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
