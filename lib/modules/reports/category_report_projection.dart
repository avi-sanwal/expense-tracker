import '../../core/db/ledger_repository.dart' show LedgerCategory;
import 'ledger_spending_report.dart';

enum CategoryReportGroupKind { label, uncategorized, unavailable }

final class CategoryReportGroup {
  CategoryReportGroup._(this.kind, this.label, List<CategoryReportCategory> categories)
      : categories = List.unmodifiable(categories),
        minorUnits = categories.fold(BigInt.zero, (sum, category) => sum + category.minorUnits);

  final CategoryReportGroupKind kind;
  final String label;
  final List<CategoryReportCategory> categories;
  final BigInt minorUnits;
}

final class CategoryReportCategory {
  CategoryReportCategory._(this.id, this.name, this.isBuiltIn, List<LedgerReportedExpense> entries)
      : entries = List.unmodifiable(entries),
        minorUnits = entries.fold(BigInt.zero, (sum, entry) => sum + entry.minorUnits);

  final String? id;
  final String name;
  final bool? isBuiltIn;
  final List<LedgerReportedExpense> entries;
  final BigInt minorUnits;
}

/// Projects one already filtered period and currency into local report groups.
final class CategoryReportProjection {
  factory CategoryReportProjection(LedgerExpenseTotals totals, Iterable<LedgerCategory> categories) {
    final byId = {for (final category in categories) category.id: category};
    final grouped = <(CategoryReportGroupKind, String), Map<String?, List<LedgerReportedExpense>>>{};
    for (final entry in totals.expenses) {
      final id = entry.categoryId;
      final category = id == null ? null : byId[id];
      final key = id == null
          ? (CategoryReportGroupKind.uncategorized, 'Uncategorized')
          : category == null
              ? (CategoryReportGroupKind.unavailable, 'Category unavailable')
              : (CategoryReportGroupKind.label, category.reportingLabelOverride ?? category.primaryLabel);
      final buckets = grouped.putIfAbsent(key, () => {});
      (buckets[id] ??= []).add(entry);
    }
    return CategoryReportProjection._([
      for (final group in grouped.entries)
        CategoryReportGroup._(group.key.$1, group.key.$2, [
          for (final bucket in group.value.entries)
            CategoryReportCategory._(
              bucket.key,
              bucket.key == null ? 'Uncategorized' : byId[bucket.key]?.name ?? 'Category unavailable',
              byId[bucket.key]?.isBuiltIn,
              bucket.value,
            ),
        ]),
    ]);
  }

  CategoryReportProjection._(List<CategoryReportGroup> groups)
      : groups = List.unmodifiable(groups);

  final List<CategoryReportGroup> groups;
}
