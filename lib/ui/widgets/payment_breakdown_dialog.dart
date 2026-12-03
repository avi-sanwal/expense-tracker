import 'package:flutter/material.dart';

import '../../models/inr_paise_parser.dart';
import '../../models/ledger_entry.dart';
import '../../models/ledger_payment_split.dart';
import '../format_ledger_money.dart';

Future<List<LedgerPaymentComponent>?> showPaymentBreakdownDialog(
  BuildContext context, {
  required MinorUnitMoney amount,
  required List<LedgerPaymentComponent> components,
}) => showDialog<List<LedgerPaymentComponent>>(
  context: context,
  builder: (_) => _PaymentBreakdownDialog(amount: amount, components: components),
);

class _PaymentBreakdownDialog extends StatefulWidget {
  const _PaymentBreakdownDialog({required this.amount, required this.components});

  final MinorUnitMoney amount;
  final List<LedgerPaymentComponent> components;

  @override
  State<_PaymentBreakdownDialog> createState() => _PaymentBreakdownDialogState();
}

class _PaymentBreakdownDialogState extends State<_PaymentBreakdownDialog> {
  late final Map<LedgerPaymentComponentKind, TextEditingController> _controllers;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final kind in LedgerPaymentComponentKind.values)
        kind: TextEditingController(),
    };
    for (final component in widget.components) {
      _controllers[component.kind]!.text = _inputAmount(component.amount.minorUnits);
    }
  }

  String _inputAmount(int value) {
    final precision = widget.amount.currencyPrecision;
    final digits = BigInt.from(value).abs().toString().padLeft(precision + 1, '0');
    if (precision == 0) return digits;
    final decimal = digits.length - precision;
    return '${digits.substring(0, decimal)}.${digits.substring(decimal)}';
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  LedgerPaymentSplit? _parse() {
    final components = <LedgerPaymentComponent>[];
    for (final kind in LedgerPaymentComponentKind.values) {
      final input = _controllers[kind]!.text;
      if (input.length > 255) return null;
      final trimmed = input.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('-')) return null;
      final magnitude = trimmed.startsWith('+') ? trimmed.substring(1) : trimmed;
      final signed = widget.amount.minorUnits < 0 ? '-$magnitude' : magnitude;
      final units = parseDecimalToMinorUnits(
        signed,
        currencyPrecision: widget.amount.currencyPrecision,
      );
      if (units == null || units == 0) return null;
      components.add(LedgerPaymentComponent(
        kind: kind,
        amount: MinorUnitMoney(
          minorUnits: units,
          currencyCode: widget.amount.currencyCode,
          currencyPrecision: widget.amount.currencyPrecision,
        ),
      ));
    }
    try {
      return LedgerPaymentSplit(observedAmount: widget.amount, components: components);
    } on ArgumentError {
      return null;
    }
  }

  void _save() {
    final split = _parse();
    if (split == null || split.components.isEmpty) {
      setState(() => _error = 'Enter positive amounts with valid decimal places. The total cannot exceed the payment.');
      return;
    }
    Navigator.pop(context, split.components);
  }

  @override
  Widget build(BuildContext context) {
    final split = _parse();
    final paymentAmount = formatLedgerMinorUnits(
      BigInt.from(widget.amount.minorUnits).abs(),
      (currencyCode: widget.amount.currencyCode, currencyPrecision: widget.amount.currencyPrecision),
    );
    final unresolved = split == null
        ? 'Check amounts'
        : formatLedgerMinorUnits(split.unresolvedAmountMinorUnits.abs(), (
            currencyCode: widget.amount.currencyCode,
            currencyPrecision: widget.amount.currencyPrecision,
          ));
    return AlertDialog(
      title: const Text('Payment breakdown'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Payment amount: $paymentAmount'),
            const Text('Enter only amounts supported by your records. Include interest or fees only when first recorded by this payment to avoid counting them twice.'),
            for (final (kind, label) in [
              (LedgerPaymentComponentKind.principal, 'Principal'),
              (LedgerPaymentComponentKind.interest, 'Interest'),
              (LedgerPaymentComponentKind.fee, 'Fees'),
            ])
              TextField(
                controller: _controllers[kind],
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: label),
                onChanged: (_) => setState(() => _error = null),
              ),
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: split != null && split.components.isEmpty
                  ? Text(widget.components.isEmpty
                      ? 'No components entered. Add a supported amount to save.'
                      : 'No components entered. Use Remove breakdown to remove the saved breakdown.')
                  : Text('Unresolved: $unresolved'),
            ),
            if (_error case final error?)
              Semantics(
                liveRegion: true,
                child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (widget.components.isNotEmpty)
          TextButton(
            onPressed: () => Navigator.pop(context, <LedgerPaymentComponent>[]),
            child: const Text('Remove breakdown'),
          ),
        FilledButton(
          onPressed: split != null && split.components.isEmpty ? null : _save,
          child: const Text('Save breakdown'),
        ),
      ],
    );
  }
}
