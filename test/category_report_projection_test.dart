import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/reports/category_report_projection.dart';
import 'package:expense_log_app/modules/reports/ledger_spending_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('groups signed report entries by effective label and distinct category IDs', () {
    final expenses = [
      _entry('first', -1000, 'one'),
      _entry('second', -200, 'two'),
      _entry('none', -30, null),
      _entry('missing', -40, 'missing'),
      _entry('refund', 300, null, refund: true),
    ];
    final report = LedgerSpendingReport.forPeriod(
      expenses,
      startDate: DateTime.utc(2026, 1, 1),
      endDateExclusive: DateTime.utc(2026, 2, 1),
      refundLinks: const [(refundEntryId: 'refund', expenseEntryId: 'first', componentKind: null)],
    );
    final totals = report.expensesByCurrency.values.single;
    final projection = CategoryReportProjection(totals, const [
      (id: 'one', name: 'Same', primaryLabel: 'Original', reportingLabelOverride: 'Local', isBuiltIn: true),
      (id: 'two', name: 'Same', primaryLabel: 'Local', reportingLabelOverride: null, isBuiltIn: false),
    ]);
    final local = projection.groups.singleWhere((group) => group.label == 'Local');
    expect(local.minorUnits, BigInt.from(900));
    expect(local.categories.map((category) => category.id), unorderedEquals(['one', 'two']));
    final first = local.categories.singleWhere((category) => category.id == 'one');
    expect(first.name, 'Same');
    expect(first.minorUnits, BigInt.from(700));
    expect(first.entries.map((entry) => entry.entry.id), ['first', 'refund']);
    expect(first.entries.last.minorUnits, BigInt.from(-300));
    final uncategorized = projection.groups.singleWhere((group) => group.label == 'Uncategorized');
    expect(uncategorized.categories.single.id, isNull);
    final unavailable = projection.groups.singleWhere((group) => group.label == 'Category unavailable');
    expect(unavailable.categories.single.id, 'missing');
    expect(projection.groups.fold(BigInt.zero, (sum, group) => sum + group.minorUnits), totals.totalMinorUnits);
  });
}

LedgerEntry _entry(String id, int units, String? categoryId, {bool refund = false}) => LedgerEntry(
  id: id,
  userSelectedCategoryId: categoryId,
  userSelectedTreatment: refund ? LedgerEntryTreatment.refund : LedgerEntryTreatment.expense,
  observation: LedgerEntryObservation(
    amount: MinorUnitMoney(minorUnits: units, currencyCode: 'INR', currencyPrecision: 2),
    sourceDate: DateTime.utc(2026, 1, 3),
    sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
    provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
  ),
);
