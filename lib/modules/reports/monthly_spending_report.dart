import '../../models/transaction_item.dart';

class MonthlySpendingReport {
  final List<TransactionItem> expenses;
  final Map<String, double> categoryTotals;
  final double netSpending;
  final double savings;

  MonthlySpendingReport._({
    required this.expenses,
    required this.categoryTotals,
    required this.netSpending,
    required this.savings,
  });

  factory MonthlySpendingReport.forMonth(
    Iterable<TransactionItem> transactions,
    DateTime month,
  ) {
    final reportMonth = monthOf(month);
    final expenses = <TransactionItem>[];
    final categories = <String, double>{};
    var netSpending = 0.0;
    var savings = 0.0;
    for (final transaction in transactions) {
      if (transaction.possibleDuplicate ||
          monthOf(transaction.timestamp) != reportMonth) {
        continue;
      }
      switch (transaction.type) {
        case TransactionType.transfer:
          break;
        case TransactionType.savings:
          savings += transaction.amount;
        case TransactionType.expense:
        case TransactionType.refund:
          expenses.add(transaction);
          final amount = transaction.type == TransactionType.refund
              ? -transaction.amount
              : transaction.amount;
          netSpending += amount;
          categories.update(
            transaction.finalCategory,
            (total) => total + amount,
            ifAbsent: () => amount,
          );
      }
    }
    return MonthlySpendingReport._(
      expenses: List.unmodifiable(expenses),
      categoryTotals: Map.unmodifiable(categories),
      netSpending: netSpending,
      savings: savings,
    );
  }

  static DateTime monthOf(DateTime timestamp) {
    final local = timestamp.toLocal();
    return DateTime(local.year, local.month);
  }
}
