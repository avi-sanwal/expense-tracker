import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/models/ledger_payment_split.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts an exact full split in the observed currency and precision', () {
    final split = LedgerPaymentSplit(
      observedAmount: _money(-10000),
      components: [
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.principal,
          amount: _money(-9000),
        ),
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.interest,
          amount: _money(-600),
        ),
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.fee,
          amount: _money(-400),
        ),
      ],
    );

    expect(split.isFullyKnown, isTrue);
    expect(split.knownAmountMinorUnits, BigInt.from(-10000));
    expect(split.unresolvedAmountMinorUnits, BigInt.zero);
  });

  test('derives an unresolved remainder without inventing a component', () {
    final split = LedgerPaymentSplit(
      observedAmount: _money(-10000),
      components: [
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.principal,
          amount: _money(-8000),
        ),
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.interest,
          amount: _money(-500),
        ),
      ],
    );

    expect(split.isFullyKnown, isFalse);
    expect(split.knownAmountMinorUnits, BigInt.from(-8500));
    expect(split.unresolvedAmountMinorUnits, BigInt.from(-1500));
    expect(
      split.components.map((component) => component.kind),
      [
        LedgerPaymentComponentKind.principal,
        LedgerPaymentComponentKind.interest,
      ],
    );
  });

  test('rejects a known component that exceeds the observation', () {
    expect(
      () => LedgerPaymentSplit(
        observedAmount: _money(-10000),
        components: [
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.principal,
            amount: _money(-6000),
          ),
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.fee,
            amount: _money(-5000),
          ),
        ],
      ),
      throwsArgumentError,
    );
  });

  test('rejects duplicate component kinds and zero known values', () {
    expect(
      () => LedgerPaymentSplit(
        observedAmount: _money(-10000),
        components: [
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.principal,
            amount: _money(-6000),
          ),
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.principal,
            amount: _money(-4000),
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(
      () => LedgerPaymentSplit(
        observedAmount: _money(-10000),
        components: [
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.fee,
            amount: _money(0),
          ),
        ],
      ),
      throwsArgumentError,
    );
  });

  test('rejects components with the wrong sign, currency, or precision', () {
    expect(
      () => LedgerPaymentSplit(
        observedAmount: _money(-10000),
        components: [
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.principal,
            amount: _money(10000),
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(
      () => LedgerPaymentSplit(
        observedAmount: _money(-10000),
        components: [
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.principal,
            amount: _money(-10000, currencyCode: 'USD'),
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(
      () => LedgerPaymentSplit(
        observedAmount: _money(-10000),
        components: [
          LedgerPaymentComponent(
            kind: LedgerPaymentComponentKind.principal,
            amount: _money(-10000, currencyPrecision: 0),
          ),
        ],
      ),
      throwsArgumentError,
    );
  });

  test('exposes principal as non-expense and evidenced charges as expenses', () {
    expect(
      _component(LedgerPaymentComponentKind.principal, -100).isExpense,
      isFalse,
    );
    expect(
      _component(LedgerPaymentComponentKind.interest, -100).isExpense,
      isTrue,
    );
    expect(
      _component(LedgerPaymentComponentKind.fee, -100).isExpense,
      isTrue,
    );
    expect(
      _component(LedgerPaymentComponentKind.interest, 100).isExpense,
      isFalse,
    );
    expect(
      _component(LedgerPaymentComponentKind.fee, 100).isExpense,
      isFalse,
    );
  });

  test('retains a positive unresolved remainder on a credit split', () {
    final split = LedgerPaymentSplit(
      observedAmount: _money(10000),
      components: [
        _component(LedgerPaymentComponentKind.principal, 8000),
        _component(LedgerPaymentComponentKind.interest, 500),
      ],
    );

    expect(split.knownAmountMinorUnits, BigInt.from(8500));
    expect(split.unresolvedAmountMinorUnits, BigInt.from(1500));
    expect(split.isFullyKnown, isFalse);
    expect(split.components.every((component) => !component.isExpense), isTrue);
  });

  test('sums signed int64 boundary components exactly without overflow', () {
    final minimumInt64 = -9223372036854775807 - 1;
    final split = LedgerPaymentSplit(
      observedAmount: _money(minimumInt64),
      components: [
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.principal,
          amount: _money(-9223372036854775807),
        ),
        LedgerPaymentComponent(
          kind: LedgerPaymentComponentKind.fee,
          amount: _money(-1),
        ),
      ],
    );

    expect(split.isFullyKnown, isTrue);
    expect(
      split.knownAmountMinorUnits,
      BigInt.parse('-9223372036854775808'),
    );
    expect(split.unresolvedAmountMinorUnits, BigInt.zero);
  });
}

MinorUnitMoney _money(
  int minorUnits, {
  String currencyCode = 'INR',
  int currencyPrecision = 2,
}) => MinorUnitMoney(
  minorUnits: minorUnits,
  currencyCode: currencyCode,
  currencyPrecision: currencyPrecision,
);

LedgerPaymentComponent _component(LedgerPaymentComponentKind kind, int units) =>
    LedgerPaymentComponent(kind: kind, amount: _money(units));
