import 'ledger_entry.dart';

enum LedgerPaymentComponentKind { principal, interest, fee }

final class LedgerPaymentComponent {
  const LedgerPaymentComponent({required this.kind, required this.amount});

  final LedgerPaymentComponentKind kind;
  final MinorUnitMoney amount;

  bool get isExpense =>
      amount.minorUnits < 0 && kind != LedgerPaymentComponentKind.principal;
}

final class LedgerPaymentSplit {
  const LedgerPaymentSplit._({
    required this.observedAmount,
    required this.components,
    required this.knownAmountMinorUnits,
  });

  factory LedgerPaymentSplit({
    required MinorUnitMoney observedAmount,
    required List<LedgerPaymentComponent> components,
  }) {
    final observedUnits = BigInt.from(observedAmount.minorUnits);
    final snapshot = List<LedgerPaymentComponent>.unmodifiable(components);
    final kinds = <LedgerPaymentComponentKind>{};
    var knownUnits = BigInt.zero;

    for (final component in snapshot) {
      final amount = component.amount;
      if (amount.currencyCode != observedAmount.currencyCode ||
          amount.currencyPrecision != observedAmount.currencyPrecision) {
        throw ArgumentError(
          'Payment components must match the observed currency and precision.',
        );
      }

      final units = BigInt.from(amount.minorUnits);
      if (units == BigInt.zero || units.sign != observedUnits.sign) {
        throw ArgumentError(
          'Payment components must be nonzero and match the observed sign.',
        );
      }
      if (!kinds.add(component.kind)) {
        throw ArgumentError('Each payment component kind can appear only once.');
      }
      knownUnits += units;
    }

    if (knownUnits.abs() > observedUnits.abs()) {
      throw ArgumentError('Payment components exceed the observed amount.');
    }
    return LedgerPaymentSplit._(
      observedAmount: observedAmount,
      components: snapshot,
      knownAmountMinorUnits: knownUnits,
    );
  }

  final MinorUnitMoney observedAmount;
  final List<LedgerPaymentComponent> components;
  final BigInt knownAmountMinorUnits;

  BigInt get unresolvedAmountMinorUnits =>
      BigInt.from(observedAmount.minorUnits) - knownAmountMinorUnits;

  bool get isFullyKnown => unresolvedAmountMinorUnits == BigInt.zero;
}
