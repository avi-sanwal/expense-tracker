import 'package:flutter/material.dart';

import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/privacy/metadata.dart';

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key});

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  List<LedgerCategory>? _categories;
  bool _loadFailed = false;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _categories = null; _loadFailed = false; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final categories = await repository.categories();
      if (mounted) setState(() => _categories = categories);
    } on Exception {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  Future<void> _edit({LedgerCategory? category, bool editingReportingLabel = false}) async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CategoryForm(category: category, editingReportingLabel: editingReportingLabel),
    );
    if (changed == true && mounted) await _load();
  }

  Future<void> _delete(LedgerCategory category) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete category?'),
        content: Text('Delete ${category.name}? Categories used by transactions cannot be deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() { _busy = true; _message = null; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      await repository.deleteCustomCategory(category.id);
      if (mounted) await _load();
    } on CustomCategoryInUse {
      if (mounted) setState(() => _message = 'This category is used by transactions. Change those transactions before deleting it.');
    } on Exception {
      if (mounted) setState(() => _message = 'Could not delete category. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _row(LedgerCategory category) => Card(
    key: ValueKey('category-${category.id}'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          title: Text(category.name),
          subtitle: Text('${category.isBuiltIn ? 'Built-in' : 'Private'}\nReporting label: ${category.reportingLabelOverride ?? category.primaryLabel}'),
        ),
        Wrap(children: [
          if (!category.isBuiltIn) ...[
            IconButton(tooltip: 'Edit category', onPressed: _busy ? null : () => _edit(category: category), icon: const Icon(Icons.edit_outlined)),
            IconButton(tooltip: 'Delete category', onPressed: _busy ? null : () => _delete(category), icon: const Icon(Icons.delete_outline)),
          ],
          IconButton(tooltip: 'Edit reporting label', onPressed: _busy ? null : () => _edit(category: category, editingReportingLabel: true), icon: const Icon(Icons.label_outline)),
        ]),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Categories')),
    body: _loadFailed
        ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Could not load categories.'),
            TextButton(onPressed: _load, child: const Text('Retry')),
          ]))
        : _categories == null
            ? const Center(child: CircularProgressIndicator(semanticsLabel: 'Loading categories'))
            : ListView(padding: const EdgeInsets.all(16), children: [
                const Text('Categories stay on this device.'),
                if (_message != null) Semantics(liveRegion: true, child: Text(_message!)),
                FilledButton(onPressed: _busy ? null : () => _edit(), child: const Text('Add private category')),
                const Text('Private categories'),
                for (final category in _categories!) if (!category.isBuiltIn) _row(category),
                const Text('Built-in categories'),
                for (final category in _categories!) if (category.isBuiltIn) _row(category),
              ]),
  );
}

class _CategoryForm extends StatefulWidget {
  const _CategoryForm({required this.category, required this.editingReportingLabel});
  final LedgerCategory? category;
  final bool editingReportingLabel;

  @override
  State<_CategoryForm> createState() => _CategoryFormState();
}

class _CategoryFormState extends State<_CategoryForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.category?.name ?? '');
  late final _label = TextEditingController(text: widget.editingReportingLabel
      ? widget.category?.reportingLabelOverride ?? '' : widget.category?.primaryLabel ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() { _name.dispose(); _label.dispose(); super.dispose(); }

  String? _validate(String? value) => value == null || value.trim().isEmpty ||
      containsExternalNumberInCategoryText(value.trim())
      ? 'Enter a value without a full account or card number.' : null;

  Future<void> _save({bool clear = false}) async {
    if (!clear && !_form.currentState!.validate()) return;
    setState(() { _busy = true; _error = null; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final category = widget.category;
      if (widget.editingReportingLabel) {
        await repository.setCategoryReportingLabelOverride(id: category!.id, label: clear ? null : _label.text);
      } else if (category == null) {
        await repository.createCustomCategory(name: _name.text, primaryLabel: _label.text);
      } else {
        await repository.updateCustomCategory(id: category.id, name: _name.text, primaryLabel: _label.text);
      }
      if (mounted) Navigator.pop(context, true);
    } on ArgumentError {
      if (mounted) setState(() => _error = 'Enter a value without a full account or card number.');
    } on Exception {
      if (mounted) setState(() => _error = 'Could not save category. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.editingReportingLabel ? 'Reporting label' : widget.category == null ? 'Add private category' : 'Edit private category'),
    content: SingleChildScrollView(child: Form(key: _form, child: Column(mainAxisSize: MainAxisSize.min, children: [
      if (widget.editingReportingLabel) const Text('Picker name stays the same'),
      if (!widget.editingReportingLabel) TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Name'), validator: _validate),
      TextFormField(controller: _label, decoration: const InputDecoration(labelText: 'Reporting label'), validator: _validate),
      if (_error != null) Semantics(liveRegion: true, child: Text(_error!)),
    ]))),
    actions: [
      if (widget.editingReportingLabel) TextButton(onPressed: _busy ? null : () => _save(clear: true), child: const Text('Use default')),
      TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
    ],
  );
}
