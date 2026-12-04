import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../models/account_identity.dart';
import '../../models/ledger_category_rule.dart';

Map<String, String> _uniqueLabels(Map<String, String> labels,
    {Set<String> reserved = const {}}) {
  final counts = <String, int>{};
  for (final label in labels.values) {
    counts[label] = (counts[label] ?? 0) + 1;
  }
  final used = {...labels.values, ...reserved};
  final nextOrdinals = <String, int>{};
  final ids = labels.keys.toList()..sort();
  final result = <String, String>{};
  for (final id in ids) {
    final label = labels[id]!;
    if (counts[label] == 1 && !reserved.contains(label)) {
      result[id] = label;
      continue;
    }
    var ordinal = nextOrdinals[label] ?? 1;
    var candidate = '$label ($ordinal)';
    while (used.contains(candidate)) {
      ordinal++;
      candidate = '$label ($ordinal)';
    }
    used.add(candidate);
    nextOrdinals[label] = ordinal + 1;
    result[id] = candidate;
  }
  return result;
}

class CategoryRulesScreen extends StatefulWidget {
  const CategoryRulesScreen({super.key});

  @override
  State<CategoryRulesScreen> createState() => _CategoryRulesScreenState();
}

class _CategoryRulesScreenState extends State<CategoryRulesScreen> {
  final _db = AppDatabase.instance;
  late var _approved = _loadApproved();
  bool _busy = false;

  void _refreshApproved() {
    final next = _loadApproved();
    setState(() {
      _approved = next;
    });
  }

  Future<({List<LedgerCategoryRule> rules, List<LedgerCategory> categories, List<Account> accounts})>
      _loadApproved() async {
    final db = await _db.database;
    return db.transaction((transaction) async {
      final repository = LedgerRepository.inTransaction(transaction);
      return (rules: await repository.categoryRules(),
        categories: await repository.categories(), accounts: await repository.accounts());
    });
  }

  Future<void> _deleteApproved(LedgerCategoryRule rule, String category, String scope) async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Delete approved rule?'),
      content: Text('Merchant: ${rule.key}\nCategory: $category\nScope: $scope\n\n'
          'This removes the rule from this device. Existing transactions stay unchanged.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ));
    if (confirmed != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      final repository = LedgerRepository(await _db.database);
      await repository.deleteCategoryRule(rule);
      if (mounted) _refreshApproved();
    } on StateError {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The rule changed. Refresh and try again.')));
        _refreshApproved();
      }
    } on DatabaseException {
      AppLogger.error('CategoryRulesScreen', 'Could not delete approved rule');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not delete the rule. Try again.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Category rules')),
    body: FutureBuilder(
      future: _approved,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: TextButton(
            onPressed: _refreshApproved,
            child: const Text('Could not load approved rules. Try again'),
          ));
        }
        final data = snapshot.data;
        if (data == null) return const Center(child: CircularProgressIndicator(semanticsLabel: 'Loading approved rules'));
        String accountLabel(Account account) {
          final label = account.alias ?? account.institution ?? account.type.name;
          return account.suffix == null ? label : '$label - ending ${account.suffix}';
        }
        final categoryLabels = {for (final category in data.categories) category.id: category.name};
        final accountLabels = {for (final account in data.accounts) account.id: accountLabel(account)};
        for (final rule in data.rules) {
          categoryLabels.putIfAbsent(rule.categoryId, () => 'Category unavailable');
          final accountId = rule.accountId;
          if (accountId != null) {
            accountLabels.putIfAbsent(accountId, () => 'Account unavailable');
          }
        }
        final categoryNames = _uniqueLabels(categoryLabels);
        final accountNames = _uniqueLabels(accountLabels, reserved: {'All accounts'});
        String categoryName(String id) => categoryNames[id]!;
        String scopeName(String? id) => id == null ? 'All accounts' : accountNames[id]!;
        return ListView(padding: const EdgeInsets.all(16), children: [
          Semantics(header: true, child: Text('Approved local rules', style: Theme.of(context).textTheme.titleMedium)),
          const Text('Used for matching where supported. Rules stay on this device.'),
          if (data.rules.isEmpty) const ListTile(title: Text('No approved local rules.')),
          for (final rule in data.rules)
            ListTile(
              title: Text(rule.key),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Category: ${categoryName(rule.categoryId)}'),
                Text('Scope: ${scopeName(rule.accountId)}'),
              ]),
              trailing: IconButton(tooltip: 'Delete approved rule. Merchant: ${jsonEncode(rule.key)}. '
                  'Category: ${jsonEncode(categoryName(rule.categoryId))}. Scope: ${jsonEncode(scopeName(rule.accountId))}',
                onPressed: _busy ? null : () => _deleteApproved(rule, categoryName(rule.categoryId), scopeName(rule.accountId)),
                icon: const Icon(Icons.delete_outline)),
            ),
        ]);
      },
    ),
  );
}
