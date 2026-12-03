import 'package:flutter/material.dart';

import '../../core/db/app_database.dart';
import '../../modules/categorisation/heuristic_categoriser.dart';

class CategoryRulesScreen extends StatefulWidget {
  const CategoryRulesScreen({super.key});

  @override
  State<CategoryRulesScreen> createState() => _CategoryRulesScreenState();
}

class _CategoryRulesScreenState extends State<CategoryRulesScreen> {
  final _db = AppDatabase.instance;
  late var _rules = _db.getCategoryRules();
  bool _busy = false;

  Future<void> _update(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
      if (mounted) setState(() => _rules = _db.getCategoryRules());
    } on FormatException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not update the rule. Try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addRule() async {
    final form = GlobalKey<FormState>();
    var keyword = '';
    String? category;
    final rule = await showDialog<(String, String)>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add user-owned rule'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Merchant phrase'),
                onChanged: (value) => keyword = value.trim(),
                validator: (_) =>
                    keyword.isEmpty ? 'Enter a merchant phrase.' : null,
              ),
              DropdownButtonFormField<String>(
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Category'),
                items: [
                  for (final name in HeuristicCategoriser.categories)
                    DropdownMenuItem(value: name, child: Text(name)),
                ],
                onChanged: (value) => category = value,
                validator: (value) =>
                    value == null ? 'Choose a category.' : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(context, (keyword, category!));
              }
            },
            child: const Text('Save rule'),
          ),
        ],
      ),
    );
    if (!mounted || rule == null) return;
    await _update(() => _db.saveUserOwnedRule(rule.$1, rule.$2));
  }

  Future<void> _deleteRule(
    String keyword, {
    required bool modelGenerated,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete category rule?'),
        content: Text(
          'Delete the saved rule for "$keyword" from this device?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _update(
      () => modelGenerated
          ? _db.deleteModelGeneratedRule(keyword)
          : _db.deleteUserOwnedRule(keyword),
    );
  }

  Widget _ruleTile(
    MapEntry<String, String> rule, {
    required bool modelGenerated,
  }) => ListTile(
    title: Text(rule.key),
    subtitle: Text(rule.value),
    trailing: Wrap(
      children: [
        if (modelGenerated)
          IconButton(
            tooltip: 'Verify rule for ${rule.key}',
            onPressed: _busy
                ? null
                : () => _update(
                    () => _db.saveUserOwnedRule(rule.key, rule.value),
                  ),
            icon: const Icon(Icons.check),
          ),
        IconButton(
          tooltip: 'Delete rule for ${rule.key}',
          onPressed: _busy
              ? null
              : () => _deleteRule(rule.key, modelGenerated: modelGenerated),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Category rules')),
    body: FutureBuilder(
      future: _rules,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: () => setState(() => _rules = _db.getCategoryRules()),
              child: const Text('Could not load rules. Try again'),
            ),
          );
        }
        final rules = snapshot.data;
        if (rules == null)
          return const Center(child: CircularProgressIndicator());
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Saved, model-generated, and prebuilt rules are not applied to new ledger entries yet. '
              'Saved rules remain on this device.',
            ),
            const SizedBox(height: 16),
            Text('User-owned', style: Theme.of(context).textTheme.titleMedium),
            if (rules.userOwned.isEmpty)
              const ListTile(title: Text('No user-owned rules.')),
            for (final rule in rules.userOwned.entries)
              _ruleTile(rule, modelGenerated: false),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _addRule,
                icon: const Icon(Icons.add),
                label: const Text('Add rule'),
              ),
            ),
            const Divider(),
            Text(
              'Model-generated',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (rules.modelGenerated.isEmpty)
              const ListTile(
                title: Text('No model-generated rules.'),
              ),
            for (final rule in rules.modelGenerated.entries)
              _ruleTile(rule, modelGenerated: true),
            const Divider(),
            ExpansionTile(
              title: const Text('Prebuilt'),
              children: [
                for (final rule
                    in HeuristicCategoriser.prebuiltCategoryKeywords.entries)
                  ListTile(
                    title: Text(rule.key),
                    subtitle: Text(rule.value.join(', ')),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );
}
