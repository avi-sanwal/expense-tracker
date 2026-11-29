import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/app_database.dart';
import '../../models/transaction_item.dart';
import '../../modules/categorisation/heuristic_categoriser.dart';

enum TransactionDetailsResult { saved, deleted }

Future<TransactionDetailsResult?> showTransactionDetailsSheet(
  BuildContext context,
  TransactionItem transaction,
) => showModalBottomSheet<TransactionDetailsResult>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  isDismissible: false,
  enableDrag: false,
  builder: (_) => _TransactionDetailsSheet(transaction: transaction),
);

class _TransactionDetailsSheet extends StatefulWidget {
  const _TransactionDetailsSheet({required this.transaction});

  final TransactionItem transaction;

  @override
  State<_TransactionDetailsSheet> createState() => _TransactionDetailsSheetState();
}

class _TransactionDetailsSheetState extends State<_TransactionDetailsSheet> {
  final _form = GlobalKey<FormState>();
  late final _amount = TextEditingController(text: widget.transaction.amount.toString());
  late DateTime _date = widget.transaction.timestamp.toLocal();
  late TransactionType _type = widget.transaction.type;
  late String _category = widget.transaction.finalCategory;
  late final String _keyword = HeuristicCategoriser.extractLocalKeyword(widget.transaction.merchant);
  bool _learn = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _selectDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(_date.year < 1900 ? _date.year : 1900),
      lastDate: DateTime(_date.year > 2100 ? _date.year : 2100, 12, 31),
    );
    if (!mounted || picked == null) return;
    setState(() => _date = picked);
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    final original = widget.transaction;
    final local = original.timestamp.toLocal();
    final dateChanged = !DateUtils.isSameDay(local, _date);
    final editedDate = DateTime(_date.year, _date.month, _date.day, local.hour,
        local.minute, local.second, local.millisecond, local.microsecond);
    final edited = original.copyWith(
      amount: double.parse(_amount.text.trim()),
      timestamp: dateChanged ? editedDate : original.timestamp,
      type: _type,
      finalCategory: _category,
      isCorrected: _category != original.autoCategory,
      needsReview: false,
    );
    await _perform(TransactionDetailsResult.saved, () => AppDatabase.instance.updateTransaction(
      original: original,
      edited: edited,
      learnedKeyword: _learn ? _keyword : null,
      analyticsToken: _category != original.finalCategory
          ? HeuristicCategoriser.scrubForAnalytics(original.merchant)
          : null,
    ));
  }

  Future<void> _perform(TransactionDetailsResult result, Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } on TransactionChangedException {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'This transaction changed. Close and reopen its details.';
      });
      return;
    } on Exception {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not update the transaction. Please try again.';
      });
      return;
    }
    if (mounted) Navigator.pop(context, result);
  }

  String get _sourceLabel => switch (widget.transaction.source) {
    'manual' => 'Manual entry',
    'notification' => 'Notification',
    'alert' => 'Pasted alert',
    'csv' => 'CSV statement',
    'excel' => 'Excel statement',
    final source => source,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final categories = { ...HeuristicCategoriser.categories, _category };
    final original = widget.transaction;
    return PopScope(
      canPop: !_busy,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Form(
              key: _form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Transaction details', style: theme.textTheme.titleLarge),
                    trailing: IconButton(
                      tooltip: 'Close',
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                  Text(original.merchant, style: theme.textTheme.titleMedium),
                  Text('Source: $_sourceLabel'),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _amount,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: 'Amount (\u20b9)', border: OutlineInputBorder()),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    validator: (value) {
                      final amount = double.tryParse(value?.trim() ?? '');
                      return amount == null || !amount.isFinite || amount <= 0
                          ? 'Enter an amount greater than zero.' : null;
                    },
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _selectDate,
                    icon: const Icon(Icons.calendar_today_outlined),
                    label: Text('Date: ${DateFormat.yMMMd().format(_date)}'),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<TransactionType>(
                    initialValue: _type,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Type', border: OutlineInputBorder()),
                    items: [for (final type in TransactionType.values)
                      DropdownMenuItem(value: type, child: Text('${type.name[0].toUpperCase()}${type.name.substring(1)}'))],
                    onChanged: _busy ? null : (type) => setState(() => _type = type!),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _category,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Category', border: OutlineInputBorder()),
                    items: [for (final category in categories) DropdownMenuItem(value: category, child: Text(category))],
                    onChanged: _busy ? null : (category) => setState(() => _category = category!),
                  ),
                  if (_keyword.isNotEmpty)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Use this category for future matches'),
                      subtitle: Text('Matches entries containing "$_keyword".'),
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _learn,
                      onChanged: _busy ? null : (value) => setState(() => _learn = value ?? false),
                    ),
                  if (_error case final error?)
                    Semantics(liveRegion: true, child: Text(error, style: TextStyle(color: theme.colorScheme.error))),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _busy ? null : _save,
                    child: Text(
                      original.needsReview
                          ? (original.possibleDuplicate ? 'Save and review category' : 'Save and mark reviewed')
                          : 'Save changes',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _busy ? null : () => _perform(
                      TransactionDetailsResult.deleted,
                      () => AppDatabase.instance.deleteTransaction(original),
                    ),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete transaction'),
                    style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
