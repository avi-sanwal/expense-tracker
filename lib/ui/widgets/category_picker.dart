import 'package:flutter/material.dart';

import '../../core/db/ledger_repository.dart';
import '../../modules/categories/built_in_category_catalog.dart';

/// Lets the user choose an existing category without changing it.
class CategoryPicker extends StatefulWidget {
  const CategoryPicker({
    super.key,
    required this.catalog,
    required this.categories,
    required this.selectedId,
    required this.onSelected,
    this.onCreatePrivateCategory,
  });

  final BuiltInCategoryCatalog catalog;
  final List<LedgerCategory> categories;
  final String? selectedId;
  final ValueChanged<String?> onSelected;
  final VoidCallback? onCreatePrivateCategory;

  @override
  State<CategoryPicker> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<CategoryPicker> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _normalize(String text) =>
      text.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Widget _categoryRow(LedgerCategory category) => ListTile(
    title: Text(category.name),
    subtitle: Text(category.isBuiltIn ? 'Built-in' : 'Private'),
    selected: widget.selectedId == category.id,
    trailing: widget.selectedId == category.id ? const Icon(Icons.check) : null,
    onTap: () => widget.onSelected(category.id),
  );

  @override
  Widget build(BuildContext context) {
    final builtIns = {
      for (final category in widget.categories)
        if (category.isBuiltIn) category.id: category,
    };
    final privateCategories = widget.categories.where((category) => !category.isBuiltIn).toList();
    final query = _normalize(_query);
    final matchingBuiltIns = query.isEmpty ? <LedgerCategory>[] : [
      for (final category in widget.catalog.searchCategories(query))
        if (builtIns[category.uuid] case final saved?) saved,
    ];
    final matchingPrivate = query.isEmpty ? <LedgerCategory>[] : privateCategories
        .where((category) => _normalize(category.name).contains(query)).toList();
    final selectedKnown = widget.selectedId == null ||
        widget.categories.any((category) => category.id == widget.selectedId);

    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: _search,
            decoration: const InputDecoration(
              labelText: 'Search categories',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        ListTile(
          title: const Text('Uncategorized'),
          selected: widget.selectedId == null,
          trailing: widget.selectedId == null ? const Icon(Icons.check) : null,
          onTap: () => widget.onSelected(null),
        ),
        if (!selectedKnown)
          const ListTile(title: Text('Selected category unavailable')),
        if (query.isEmpty) ...[
          for (final group in widget.catalog.groups)
            ExpansionTile(
              title: Text(group.name),
              children: [
                for (final category in widget.catalog.categoriesInGroup(group.name))
                  if (builtIns[category.uuid] case final saved?) _categoryRow(saved),
              ],
            ),
          ExpansionTile(
            title: const Text('Private'),
            children: [
              if (privateCategories.isEmpty)
                const ListTile(title: Text('No private categories')),
              if (privateCategories.isEmpty && widget.onCreatePrivateCategory != null)
                TextButton(onPressed: widget.onCreatePrivateCategory, child: const Text('Add private category')),
              for (final category in privateCategories) _categoryRow(category),
            ],
          ),
        ] else ...[
          if (matchingBuiltIns.isEmpty && matchingPrivate.isEmpty) ...[
            Semantics(liveRegion: true, child: const ListTile(title: Text('No categories found.'))),
            if (widget.onCreatePrivateCategory != null)
              TextButton(onPressed: widget.onCreatePrivateCategory, child: const Text('Add private category')),
            TextButton(
              onPressed: () => setState(() { _search.clear(); _query = ''; }),
              child: const Text('Clear search'),
            ),
          ],
          for (final category in matchingBuiltIns) _categoryRow(category),
          for (final category in matchingPrivate) _categoryRow(category),
        ],
      ],
    );
  }
}
