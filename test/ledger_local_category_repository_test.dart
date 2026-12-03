import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('private categories and overrides survive reseeding and a new reader', () async {
    final fixture = _CategoryDatabase();
    final db = await fixture.open();
    final repository = LedgerRepository(db);
    final json = jsonDecode(File(BuiltInCategoryCatalog.assetPath).readAsStringSync())
        as Map<String, dynamic>;
    final catalog = BuiltInCategoryCatalog.fromJsonString(jsonEncode(json));
    final builtIn = catalog.categories.firstWhere((category) => category.labels.length > 1);
    await repository.seedCategories(catalog);

    final id = await repository.createCustomCategory(
      name: '  Piano lessons  ', primaryLabel: '  Family budget  ',
    );
    expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    await repository.setCategoryReportingLabelOverride(id: builtIn.uuid, label: '  My reporting group  ');
    await repository.setCategoryReportingLabelOverride(id: id, label: '  Private group  ');

    final changed = (json['categories'] as List<dynamic>).cast<Map<String, dynamic>>()
        .firstWhere((row) => row['uuid'] == builtIn.uuid);
    changed['primary_name'] = '${builtIn.primaryName} updated';
    changed['primary_label'] = builtIn.labels.firstWhere((label) => label != builtIn.primaryLabel);
    await repository.seedCategories(BuiltInCategoryCatalog.fromJsonString(jsonEncode(json)));

    final read = await LedgerRepository(db).categories();
    final savedBuiltIn = read.singleWhere((category) => category.id == builtIn.uuid);
    expect(savedBuiltIn.isBuiltIn, isTrue);
    expect(savedBuiltIn.name, changed['primary_name']);
    expect(savedBuiltIn.primaryLabel, changed['primary_label']);
    expect(savedBuiltIn.reportingLabelOverride, 'My reporting group');
    final custom = read.singleWhere((category) => category.id == id);
    expect(custom.isBuiltIn, isFalse);
    expect(custom.name, 'Piano lessons');
    expect(custom.primaryLabel, 'Family budget');
    expect(custom.reportingLabelOverride, 'Private group');

    await repository.updateCustomCategory(id: id, name: '  Lessons  ', primaryLabel: '  Family  ');
    await repository.setCategoryReportingLabelOverride(id: id, label: null);
    final updated = (await LedgerRepository(db).categories()).singleWhere((category) => category.id == id);
    expect(updated.name, 'Lessons');
    expect(updated.primaryLabel, 'Family');
    expect(updated.reportingLabelOverride, isNull);
  });

  test('private category text may contain numbers and is trimmed', () async {
    final repository = LedgerRepository(await _CategoryDatabase().open());
    final id = await repository.createCustomCategory(
      name: '  FY 2025-26 taxes  ', primaryLabel: '  Budget 2026  ',
    );
    var category = (await repository.categories()).singleWhere((row) => row.id == id);
    expect(category.name, 'FY 2025-26 taxes');
    expect(category.primaryLabel, 'Budget 2026');

    await repository.updateCustomCategory(
      id: id, name: '  Piano 2025/2026  ', primaryLabel: '  Family 1234  ',
    );
    await repository.setCategoryReportingLabelOverride(id: id, label: '  FY 2025-26  ');
    category = (await repository.categories()).singleWhere((row) => row.id == id);
    expect(category.name, 'Piano 2025/2026');
    expect(category.primaryLabel, 'Family 1234');
    expect(category.reportingLabelOverride, 'FY 2025-26');

    final ordinary = await repository.createCustomCategory(
      name: '  Form 16 2025  ', primaryLabel: '  Class 10 2025  ',
    );
    await repository.setCategoryReportingLabelOverride(
      id: ordinary, label: '  Form 16 2025  ',
    );
    final saved = (await repository.categories()).singleWhere((row) => row.id == ordinary);
    expect(saved.name, 'Form 16 2025');
    expect(saved.primaryLabel, 'Class 10 2025');
    expect(saved.reportingLabelOverride, 'Form 16 2025');
    await repository.updateCustomCategory(
      id: ordinary, name: 'Card 1234', primaryLabel: 'Class 10 2025',
    );
    expect((await repository.categories()).singleWhere((row) => row.id == ordinary).name, 'Card 1234');
    await repository.updateCustomCategory(
      id: ordinary, name: 'Card ending in 1234', primaryLabel: 'Credit card FY 2025-26',
    );
    final ending = (await repository.categories()).singleWhere((row) => row.id == ordinary);
    expect(ending.name, 'Card ending in 1234');
    expect(ending.primaryLabel, 'Credit card FY 2025-26');
  });

  test('rejects full numbers in private category text without changing saved data', () async {
    final repository = LedgerRepository(await _CategoryDatabase().open());
    final id = await repository.createCustomCategory(name: 'Sample', primaryLabel: 'Personal');
    await repository.setCategoryReportingLabelOverride(id: id, label: 'Family');
    for (final invalid in [
      'Card 1234 5678',
      'Account 1234 5678',
      'Card ending in 1234 5678',
      'Account ending with 1234 5678',
      'Credit card 2025-26',
      'Card 1234567890123456',
      'Card 1234 5678 9012 3456',
      'Card 1234-5678-9012-3456',
      'Card \u0661\u0662\u0663\u0664\u0665\u0666\u0667\u0668\u0669\u0660\u0661\u0662\u0663\u0664\u0665\u0666',
      'Account 123202526987654',
    ]) {
      await expectLater(repository.createCustomCategory(name: invalid, primaryLabel: 'Personal'), throwsArgumentError);
      await expectLater(repository.createCustomCategory(name: 'Sample', primaryLabel: invalid), throwsArgumentError);
      await expectLater(repository.updateCustomCategory(id: id, name: invalid, primaryLabel: 'Changed'), throwsArgumentError);
      await expectLater(repository.updateCustomCategory(id: id, name: 'Changed', primaryLabel: invalid), throwsArgumentError);
      await expectLater(repository.setCategoryReportingLabelOverride(id: id, label: invalid), throwsArgumentError);
    }
    final categories = await repository.categories();
    expect(categories, hasLength(1));
    expect(categories.single.name, 'Sample');
    expect(categories.single.primaryLabel, 'Personal');
    expect(categories.single.reportingLabelOverride, 'Family');
  });

  test('rejects invalid edits and protects built-in and referenced categories', () async {
    final fixture = _CategoryDatabase();
    final repository = LedgerRepository(await fixture.open());
    final catalog = BuiltInCategoryCatalog.fromJsonString(
      File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
    );
    await repository.seedCategories(catalog);
    final builtinId = catalog.categories.first.uuid;
    final id = await repository.createCustomCategory(name: 'Sample', primaryLabel: 'Personal');
    fixture.referencedIds.add(id);

    await expectLater(repository.createCustomCategory(name: '  ', primaryLabel: 'Personal'), throwsArgumentError);
    await expectLater(repository.createCustomCategory(name: 'Sample', primaryLabel: '  '), throwsArgumentError);
    await expectLater(repository.updateCustomCategory(id: id, name: ' ', primaryLabel: 'Personal'), throwsArgumentError);
    await expectLater(repository.setCategoryReportingLabelOverride(id: id, label: '  '), throwsArgumentError);
    await expectLater(repository.updateCustomCategory(id: builtinId, name: 'Changed', primaryLabel: 'Personal'), throwsStateError);
    await expectLater(repository.deleteCustomCategory(builtinId), throwsStateError);
    await expectLater(repository.deleteCustomCategory('missing'), throwsStateError);
    await expectLater(repository.deleteCustomCategory(id), throwsA(isA<CustomCategoryInUse>()));
    expect((await repository.categories()).any((category) => category.id == id), isTrue);
    fixture.referencedIds.clear();
    await repository.deleteCustomCategory(id);
    expect((await repository.categories()).any((category) => category.id == id), isFalse);
  });
}

class _CategoryDatabase {
  final rows = <String, Map<String, Object?>>{};
  final referencedIds = <String>{};
  int _nextTransaction = 0;

  Future<Database> open() async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, _handle);
    final db = await openDatabase('/sample/local-categories.db');
    addTearDown(() async {
      await db.close();
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    return db;
  }

  Future<Object?> _handle(MethodCall call) async {
    final args = call.arguments as Map<Object?, Object?>;
    final sql = args['sql'] as String? ?? '';
    final values = List<Object?>.from(args['arguments'] as List? ?? const []);
    switch (call.method) {
      case 'openDatabase':
        return {'id': 1};
      case 'closeDatabase':
        return null;
      case 'execute':
        if (sql.startsWith('BEGIN')) return {'transactionId': ++_nextTransaction};
        return null;
      case 'query':
        if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
        if (sql.contains('FROM ledger_categories')) {
          final result = rows.values.where((row) =>
              (!sql.contains('WHERE') || values.contains(row['id'])) &&
              (!sql.contains('is_builtin = 0') || row['is_builtin'] == 0));
          return result.map(Map<String, Object?>.of).toList();
        }
        if (sql.contains('FROM ledger_entries')) {
          return referencedIds.where(values.contains).map((id) => {'selected_category_id': id}).toList();
        }
      case 'insert':
        if (sql.contains('INTO ledger_categories')) {
          final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!
              .split(',').map((column) => column.trim()).toList();
          final row = <String, Object?>{for (var i = 0; i < columns.length; i++) columns[i]: values[i]};
          final id = row['id'] as String;
          if (rows.containsKey(id)) throw PlatformException(code: 'sqlite_error', message: 'UNIQUE constraint failed');
          rows[id] = row;
          return 1;
        }
      case 'update':
        if (sql.startsWith('UPDATE ledger_categories')) {
          final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
              .firstMatch(sql)!.group(1)!.split(',');
          final placeholderCount = assignments.where((assignment) =>
              assignment.split('=')[1].trim() == '?').length;
          final id = values[placeholderCount] as String;
          final row = rows[id];
          if (row == null) return 0;
          final predicate = sql.substring(sql.indexOf('WHERE'));
          if (predicate.contains('is_builtin = 0') && row['is_builtin'] != 0) return 0;
          if (predicate.contains('is_builtin = 1') && row['is_builtin'] != 1) return 0;
          var index = 0;
          for (final assignment in assignments) {
            final parts = assignment.split('=');
            final expression = parts[1].trim();
            if (expression == '?') {
              row[parts[0].trim()] = values[index++];
            } else if (expression.toUpperCase() == 'NULL') {
              row[parts[0].trim()] = null;
            } else {
              throw StateError('Unexpected category assignment');
            }
          }
          return 1;
        }
        if (sql.startsWith('DELETE FROM ledger_categories')) {
          final id = values.first as String;
          final row = rows[id];
          if (row == null || (sql.contains('is_builtin = 0') && row['is_builtin'] != 0)) return 0;
          if (referencedIds.contains(id)) {
            if (sql.contains('NOT EXISTS')) return 0;
            throw PlatformException(code: 'sqlite_error', message: 'FOREIGN KEY constraint failed');
          }
          return rows.remove(id) == null ? 0 : 1;
        }
    }
    throw StateError('Unexpected database operation: ${call.method} $sql');
  }
}
