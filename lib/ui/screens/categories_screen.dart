import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../core/privacy/metadata.dart';
import '../../modules/categories/built_in_category_catalog.dart';

Future<String?> showCreatePrivateCategory(BuildContext context) => showDialog<String>(
  context: context,
  barrierDismissible: false,
  builder: (_) => const _CategoryForm(category: null, editingReportingLabel: false),
);

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key, this.onChanged});

  final VoidCallback? onChanged;

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  List<LedgerCategory>? _categories;
  BuiltInCategoryCatalog? _catalog;
  final _search = TextEditingController();
  bool _loadFailed = false;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _categories = null;
      _loadFailed = false;
    });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final categories = await repository.categories();
      final catalog = await BuiltInCategoryCatalog.loadFromAsset();
      if (mounted) {
        setState(() {
          _categories = categories;
          _catalog = catalog;
        });
      }
    } on FlutterError {
      AppLogger.error('CategoriesScreen', 'Could not load categories');
      if (mounted) setState(() => _loadFailed = true);
    } on FormatException {
      AppLogger.error('CategoriesScreen', 'Could not load categories');
      if (mounted) setState(() => _loadFailed = true);
    } on StateError {
      AppLogger.error('CategoriesScreen', 'Could not load categories');
      if (mounted) setState(() => _loadFailed = true);
    } on DatabaseException {
      AppLogger.error('CategoriesScreen', 'Could not load categories');
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  Future<void> _edit({
    LedgerCategory? category,
    bool editingReportingLabel = false,
  }) async {
    final changed = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CategoryForm(
        category: category,
        editingReportingLabel: editingReportingLabel,
      ),
    );
    if (changed != null && mounted) {
      widget.onChanged?.call();
      setState(() => _message = null);
      await _load();
    }
  }

  Future<void> _delete(LedgerCategory category) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete category?'),
        content: Text(
          'Delete ${category.name}? Categories used by transactions cannot be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
    });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      await repository.deleteCustomCategory(category.id);
      if (mounted) {
        widget.onChanged?.call();
        setState(() => _message = null);
        await _load();
      }
    } on CustomCategoryInUse {
      if (mounted) {
        setState(() => _message = 'This category is used by transactions. '
            'Change those transactions before deleting it.');
      }
    } on StateError {
      if (mounted) {
        setState(() => _message = 'This category has changed or is no longer available. Please try again.');
      }
    } on DatabaseException {
      AppLogger.error('CategoriesScreen', 'Could not delete category');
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
          subtitle: Text(
            '${category.isBuiltIn ? 'Built-in' : 'Private'}\n'
            'Reporting label: ${category.reportingLabelOverride ?? category.primaryLabel}',
          ),
        ),
        Wrap(children: [
          if (!category.isBuiltIn) ...[
            IconButton(
              tooltip: 'Edit category: ${category.name}',
              onPressed: _busy ? null : () => _edit(category: category),
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: 'Delete category: ${category.name}',
              onPressed: _busy ? null : () => _delete(category),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
          IconButton(
            tooltip: 'Edit reporting label: ${category.name}',
            onPressed: _busy ? null : () => _edit(
              category: category, editingReportingLabel: true,
            ),
            icon: const Icon(Icons.label_outline),
          ),
        ]),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final matches = query.isEmpty
        ? null
        : _catalog?.searchCategories(query).map((category) => category.uuid).toSet();
    final builtIns = _categories?.where((category) =>
        category.isBuiltIn && (matches == null || matches.contains(category.id))
    ).toList() ?? <LedgerCategory>[];
    return Scaffold(
      appBar: AppBar(title: const Text('Categories')),
      body: _loadFailed
        ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Could not load categories.'),
            TextButton(
              onPressed: () {
                setState(() => _message = null);
                _load();
              },
              child: const Text('Retry'),
            ),
          ]))
        : _categories == null
            ? const Center(child: CircularProgressIndicator(semanticsLabel: 'Loading categories'))
            : ListView(padding: const EdgeInsets.all(16), children: [
                const Text('Categories stay on this device.'),
                if (_message != null) Semantics(liveRegion: true, child: Text(_message!)),
                FilledButton(onPressed: _busy ? null : () => _edit(), child: const Text('Add private category')),
                Semantics(header: true, child: const Text('Private categories')),
                for (final category in _categories!) if (!category.isBuiltIn) _row(category),
                Semantics(header: true, child: const Text('Built-in categories')),
                TextField(
                  controller: _search,
                  decoration: const InputDecoration(labelText: 'Search built-in categories'),
                  onChanged: (_) => setState(() {}),
                ),
                if (query.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(_search.clear),
                    child: const Text('Clear search'),
                  ),
                if (query.isNotEmpty && builtIns.isEmpty)
                  Semantics(liveRegion: true, child: const Text('No categories found.')),
                for (final category in builtIns) _row(category),
              ]),
    );
  }
}

class _CategoryForm extends StatefulWidget {
  const _CategoryForm({
    required this.category,
    required this.editingReportingLabel,
  });
  final LedgerCategory? category;
  final bool editingReportingLabel;

  @override
  State<_CategoryForm> createState() => _CategoryFormState();
}

class _CategoryFormState extends State<_CategoryForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.category?.name ?? '');
  late final _label = TextEditingController(
    text: widget.editingReportingLabel
        ? widget.category?.reportingLabelOverride ?? ''
        : widget.category?.primaryLabel ?? '',
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _label.dispose();
    super.dispose();
  }

  String? _validate(String? value) {
    if (value == null || value.trim().isEmpty) return 'Enter a value.';
    if (containsExternalNumberInCategoryText(value.trim())) {
      return 'Do not enter a full account or card number.';
    }
    return null;
  }

  Future<void> _save({bool clear = false}) async {
    if (!clear && !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final category = widget.category;
      String? savedId = category?.id;
      if (widget.editingReportingLabel) {
        await repository.setCategoryReportingLabelOverride(
          id: category!.id, label: clear ? null : _label.text,
        );
      } else if (category == null) {
        savedId = await repository.createCustomCategory(
          name: _name.text, primaryLabel: _label.text,
        );
      } else {
        await repository.updateCustomCategory(
          id: category.id, name: _name.text, primaryLabel: _label.text,
        );
      }
      if (mounted) Navigator.pop(context, savedId);
    } on ArgumentError {
      if (mounted) {
        setState(() => _error = 'Could not save category. Check the entered values.');
      }
    } on StateError {
      if (mounted) {
        setState(() => _error = 'This category has changed or is no longer available. Please try again.');
      }
    } on DatabaseException {
      AppLogger.error('CategoriesScreen', 'Could not save category');
      if (mounted) setState(() => _error = 'Could not save category. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
    title: Text(widget.editingReportingLabel
        ? 'Reporting label'
        : widget.category == null ? 'Add private category' : 'Edit private category'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (widget.category == null)
            const Text('Private categories stay on this device.'),
          if (widget.editingReportingLabel) ...[
            Text('Category: ${widget.category!.name}'),
            const Text('Picker name stays the same'),
          ],
          if (!widget.editingReportingLabel)
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name'),
              validator: _validate,
            ),
          TextFormField(
            controller: _label,
            decoration: const InputDecoration(labelText: 'Reporting label'),
            validator: _validate,
          ),
          if (_error != null) Semantics(liveRegion: true, child: Text(_error!)),
        ]),
      ),
    ),
    actions: [
      if (widget.editingReportingLabel)
        TextButton(
          onPressed: _busy ? null : () => _save(clear: true),
          child: const Text('Use default'),
        ),
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
    ],
    ),
  );
}
