import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/local_id.dart';
import '../../core/logging/app_logger.dart';
import '../../models/inr_paise_parser.dart';
import '../../models/ledger_entry.dart';
import '../../modules/categorisation/expense_category_orchestrator.dart';
import '../../modules/categorisation/bundled_merchant_catalog.dart';
import '../../modules/ingestion/alert_parser.dart';
import '../../modules/ingestion/ledger_intake.dart';

Future<String?> showQuickLogSheet(BuildContext context, {BundledMerchantCatalog? merchantCatalog}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (_) => _QuickLogSheet(merchantCatalog: merchantCatalog),
  );
}

class _QuickLogSheet extends StatefulWidget {
  const _QuickLogSheet({this.merchantCatalog});
  final BundledMerchantCatalog? merchantCatalog;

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
  bool _suggesting = false;
  String? _suggestedCategoryId;
  String? _suggestedCategoryName;
  String? _selectedCategoryId;
  bool _hasCategoryOverride = false;
  String? _suggestionMessage;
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
    final capturedAt = DateTime.now();
    final selectedCategoryId = _selectedCategoryId;
    final hasCategoryOverride = _hasCategoryOverride;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final database = await AppDatabase.instance.database;
      await database.transaction((transaction) async {
        final repository = LedgerRepository.inTransaction(transaction);
        final automatic = await _resolveManualCategory(repository, merchant);
        await repository.insertEntry(
          manualLedgerEntry(
            id: newLocalId(),
            amountPaise: amountPaise,
            direction: LedgerIntakeDirection.debit,
            sourceDate: DateTime(capturedAt.year, capturedAt.month, capturedAt.day),
            sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
            capturedAt: capturedAt,
            merchantLabel: merchant,
            treatment: LedgerEntryTreatment.expense,
            categoryId: selectedCategoryId,
            automaticCategoryId: automatic.categoryId,
            hasCategoryOverride: hasCategoryOverride,
          ),
        );
      });
    } on DatabaseException {
      _manualSaveFailed();
      return;
    } on StateError {
      _manualSaveFailed();
      return;
    } on ArgumentError {
      _manualSaveFailed();
      return;
    }
    if (mounted) Navigator.of(context).pop('Expense saved.');
  }

  void _manualSaveFailed() {
    AppLogger.error('QuickLog', 'Could not save manual transaction');
    _showSaveError('Could not save this entry. Try again.');
  }

  Future<ExpenseCategoryDecision> _resolveManualCategory(
    LedgerRepository repository,
    String merchant, {
    String? selectedCategoryId,
  }) async => resolveExpenseCategoryWithMerchant(
    treatment: LedgerEntryTreatment.expense,
    selectedCategoryId: selectedCategoryId,
    merchantKey: merchant,
    accountId: null,
    approvedRules: await repository.categoryRules(),
    merchantCatalog: widget.merchantCatalog,
  );

  void _setCategoryOverride(String? categoryId) {
    setState(() {
      _selectedCategoryId = categoryId;
      _hasCategoryOverride = true;
    });
  }

  Future<void> _suggestCategory() async {
    if (_saving || _suggesting) return;
    final merchant = _merchant.text.trim();
    if (merchant.isEmpty) {
      setState(() => _suggestionMessage = 'Enter a merchant to get a suggestion.');
      return;
    }
    setState(() {
      _suggesting = true;
      _suggestionMessage = null;
      _suggestedCategoryId = null;
      _suggestedCategoryName = null;
    });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final resolution = await _resolveManualCategory(
        repository, merchant, selectedCategoryId: _selectedCategoryId,
      );
      final categories = await repository.categories();
      if (!mounted) return;
      final matches = categories.where((category) => category.id == resolution.categoryId);
      setState(() {
        if (resolution.categoryId == null) {
          _suggestionMessage = 'No category suggestion available.';
        } else if (matches.length != 1) {
          _suggestionMessage = 'The suggested category is unavailable.';
        } else {
          _suggestedCategoryId = matches.single.id;
          _suggestedCategoryName = matches.single.name;
        }
      });
    } on DatabaseException {
      AppLogger.error('QuickLog', 'Could not load category suggestion');
      if (mounted) setState(() => _suggestionMessage = 'Could not load a category suggestion. Try again.');
    } on StateError {
      AppLogger.error('QuickLog', 'Could not resolve category suggestion');
      if (mounted) setState(() => _suggestionMessage = 'Could not load a category suggestion. Try again.');
    } on ArgumentError {
      AppLogger.error('QuickLog', 'Invalid category suggestion data');
      if (mounted) setState(() => _suggestionMessage = 'Could not load a category suggestion. Try again.');
    } finally {
      if (mounted) setState(() => _suggesting = false);
    }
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
      final message = await AlertParser.saveParsedAlert(
        parsed,
        source: LedgerEntrySource.pastedAlert,
      );
      if (!mounted) return;
      Navigator.of(context).pop(message);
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
          const Text('Treatment: Expense'),
          const SizedBox(height: 8),
          TextFormField(
            controller: _merchant,
            enabled: !_saving && !_suggesting,
            onChanged: (_) => setState(() {
              _selectedCategoryId = null;
              _hasCategoryOverride = false;
              _suggestedCategoryId = null;
              _suggestedCategoryName = null;
              _suggestionMessage = null;
            }),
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
          OutlinedButton(
            onPressed: _saving || _suggesting ? null : _suggestCategory,
            child: Text(_suggesting ? 'Finding suggestion...' : 'Suggest category'),
          ),
          if (_suggestedCategoryName case final name?) ...[
            Semantics(
              liveRegion: true,
              child: Text(_hasCategoryOverride && _selectedCategoryId == null
                  ? 'Selected category: Uncategorized'
                  : _selectedCategoryId == _suggestedCategoryId
                  ? 'Selected category: $name'
                  : 'Suggested category: $name'),
            ),
            if (_selectedCategoryId != _suggestedCategoryId)
              TextButton(
                onPressed: _saving || _suggesting ? null : () => _setCategoryOverride(_suggestedCategoryId),
                child: const Text('Use suggestion'),
              )
            else
              TextButton(
                onPressed: _saving || _suggesting ? null : () => _setCategoryOverride(null),
                child: const Text('Clear category'),
              ),
          ],
          if (_suggestionMessage case final message?) Semantics(liveRegion: true, child: Text(message)),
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
            onPressed: _saving || _suggesting ? null : _saveManual,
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
