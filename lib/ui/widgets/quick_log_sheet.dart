import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/inr_paise_parser.dart';
import '../../models/transaction_item.dart';
import '../../modules/categorisation/heuristic_categoriser.dart';
import '../../modules/ingestion/alert_parser.dart';

Future<String?> showQuickLogSheet(
  BuildContext context, {
  required Map<String, String> learnedRules,
  Map<String, String> modelGeneratedRules = const {},
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (_) => _QuickLogSheet(
      learnedRules: learnedRules,
      modelGeneratedRules: modelGeneratedRules,
    ),
  );
}

class _QuickLogSheet extends StatefulWidget {
  const _QuickLogSheet({required this.learnedRules, required this.modelGeneratedRules});

  final Map<String, String> learnedRules;
  final Map<String, String> modelGeneratedRules;

  @override
  State<_QuickLogSheet> createState() => _QuickLogSheetState();
}

class _QuickLogSheetState extends State<_QuickLogSheet> {
  static const _invalidAmountMessage =
      'Enter a positive rupee amount with no fractional paise, such as 12.50.';

  final _manualForm = GlobalKey<FormState>();
  final _merchant = TextEditingController();
  final _amount = TextEditingController();
  final _alert = TextEditingController();
  final _currency = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '\u20b9',
    decimalDigits: 2,
  );

  bool _pasteAlert = false;
  bool _saving = false;
  ParsedAlert? _preview;
  String? _alertError;
  String? _saveError;

  @override
  void dispose() {
    _merchant.dispose();
    _amount.dispose();
    _alert.dispose();
    super.dispose();
  }

  void _selectMode(bool pasteAlert) {
    if (pasteAlert == _pasteAlert) return;
    setState(() {
      _pasteAlert = pasteAlert;
      _saveError = null;
    });
  }

  Future<void> _saveManual() async {
    if (_saving || !_manualForm.currentState!.validate()) return;
    final amountPaise = parseRupeesToPaise(_amount.text);
    if (amountPaise == null || amountPaise <= 0) {
      _manualForm.currentState!.validate();
      return;
    }
    final merchant = _merchant.text.trim();
    final category = HeuristicCategoriser.categorize(
      merchant,
      widget.learnedRules,
      modelGeneratedRules: widget.modelGeneratedRules,
    );
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await AppDatabase.instance.insertTransaction(
        TransactionItem(
          amount: amountPaise / 100,
          type: category.type,
          merchant: merchant,
          source: 'manual',
          timestamp: DateTime.now(),
          autoCategory: category.category,
          finalCategory: category.category,
          needsReview: category.needsReview,
        ),
      );
    } on DatabaseException {
      AppLogger.error('QuickLog', 'Could not save manual transaction');
      _showSaveError('Could not save this entry. Try again.');
      return;
    }
    if (mounted) Navigator.of(context).pop('Expense saved.');
  }

  void _previewAlert() {
    final text = _alert.text.trim();
    final parsed = text.isEmpty ? null : AlertParser.parseText(text);
    if (parsed != null) FocusScope.of(context).unfocus();
    setState(() {
      _preview = parsed;
      _saveError = null;
      _alertError = parsed != null
          ? null
          : text.isEmpty
              ? 'Paste a bank alert to continue.'
              : 'Could not read a transaction. Check the alert or log it manually.';
    });
  }

  Future<void> _saveAlert(ParsedAlert parsed) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final result = await AlertParser.saveParsedAlert(parsed, source: 'alert');
      if (!mounted) return;
      Navigator.of(context).pop(result.message);
    } on DatabaseException {
      AppLogger.error('QuickLog', 'Could not save pasted transaction alert');
      _showSaveError('Could not save this alert. Try again.');
    }
  }

  void _showSaveError(String message) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saveError = message;
    });
  }

  Widget _manualFields() {
    return Form(
      key: _manualForm,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _merchant,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Merchant / Description',
              border: OutlineInputBorder(),
            ),
            validator: (value) => value == null || value.trim().isEmpty
                ? 'Enter a merchant or description.'
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _amount,
            enabled: !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Amount (\u20b9)',
              border: OutlineInputBorder(),
            ),
            validator: (value) {
              final amountPaise = parseRupeesToPaise(value ?? '');
              if (amountPaise == null || amountPaise <= 0) {
                return _invalidAmountMessage;
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _saveManual,
            child: Text(_saving ? 'Saving...' : 'Save Manual Entry'),
          ),
        ],
      ),
    );
  }

  Widget _alertFields(BuildContext context) {
    final preview = _preview;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _alert,
          enabled: !_saving,
          minLines: 2,
          maxLines: 4,
          decoration: InputDecoration(
            labelText: 'Paste SMS / Email Alert',
            hintText: 'Example: Rs. 459 debited towards SAMPLE HOTEL',
            errorText: _alertError,
            errorMaxLines: 3,
            alignLabelWithHint: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) {
            if (_preview == null && _alertError == null && _saveError == null) {
              return;
            }
            setState(() {
              _preview = null;
              _alertError = null;
              _saveError = null;
            });
          },
        ),
        const SizedBox(height: 16),
        if (preview == null)
          FilledButton(
            onPressed: _previewAlert,
            child: const Text('Preview Alert'),
          )
        else ...[
          Semantics(
            liveRegion: true,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Review parsed transaction',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(preview.merchant),
                    Text(_currency.format(preview.amount)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _saving ? null : () => _saveAlert(preview),
            child: Text(_saving ? 'Saving...' : 'Save Alert'),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final saveError = _saveError;
    return PopScope(
      canPop: !_saving,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Log transaction',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _saving
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('Manual entry'),
                      selected: !_pasteAlert,
                      onSelected: _saving ? null : (_) => _selectMode(false),
                    ),
                    ChoiceChip(
                      label: const Text('Paste alert'),
                      selected: _pasteAlert,
                      onSelected: _saving ? null : (_) => _selectMode(true),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_pasteAlert) _alertFields(context) else _manualFields(),
                if (saveError != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      saveError,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
