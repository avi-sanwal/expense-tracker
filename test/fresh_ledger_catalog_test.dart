import 'dart:convert';

import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/db/ledger_repository.dart';
import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fresh database seeds selectable categories and updates catalog defaults in place', () async {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    final categories = <String, Map<String, Object?>>{};
    final selectedEntries = <String, String>{};
    final categoryWrites = <String>[];
    databaseFactory = databaseFactorySqflitePlugin;

    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 0}];
          if (sql.contains('FROM ledger_categories')) {
            if (sql.contains('WHERE id = ?')) {
              final category = categories[values.single];
              return category == null ? [] : [category];
            }
            return categories.values.toList();
          }
          throw StateError('Unexpected query operation');
        case 'insert':
          if (sql.contains('INTO ledger_categories')) {
            categoryWrites.add(sql);
            final id = values[0] as String;
            if (!categories.containsKey(id) || sql.toUpperCase().contains('DO UPDATE')) {
              categories[id] = {
                'id': id, 'name': values[1], 'primary_label': values[2],
                'is_builtin': values.length > 3 ? values[3] : 1,
              };
            }
          } else if (sql.contains('INTO ledger_entries')) {
            final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!
                .group(1)!.split(',').map((column) => column.trim()).toList();
            final placeholders = RegExp(r'VALUES\s*\(([^)]+)\)', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            final row = <String, Object?>{};
            var index = 0;
            for (var i = 0; i < columns.length; i++) {
              row[columns[i]] = placeholders[i].trim() == '?' ? values[index++] : null;
            }
            final categoryId = row['selected_category_id'] as String;
            if (!categories.containsKey(categoryId)) {
              throw PlatformException(code: 'sqlite_error', message: 'FOREIGN KEY constraint failed');
            }
            selectedEntries[row['id'] as String] = categoryId;
          }
          return 1;
        case 'update':
          if (sql.startsWith('UPDATE ledger_categories')) {
            categoryWrites.add(sql);
            final id = values.last as String;
            final current = categories[id];
            if (current == null ||
                (sql.contains('is_builtin = 1') && current['is_builtin'] != 1)) return 0;
            final assignments = RegExp(r'SET\s+(.+?)\s+WHERE', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            var index = 0;
            for (final assignment in assignments) {
              final parts = assignment.split('=');
              if (parts[1].trim() == '?') current[parts[0].trim()] = values[index++];
            }
            return 1;
          }
          throw StateError('Unexpected update operation');
        default:
          throw StateError('Unexpected database operation');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final catalog = await BuiltInCategoryCatalog.loadFromAsset();
    final db = await AppDatabase.instance.database;
    final repository = LedgerRepository(db);
    final seeded = await db.query('ledger_categories');
    expect(seeded, hasLength(catalog.categories.length));
    final category = catalog.categories.firstWhere((item) => item.labels.length > 1);
    expect(categories[category.uuid]?['name'], category.primaryName);
    await repository.insertEntry(LedgerEntry(
      id: 'sample-entry',
      observation: LedgerEntryObservation(
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
      userSelectedCategoryId: category.uuid,
    ));
    expect(selectedEntries['sample-entry'], category.uuid);

    final json = jsonDecode(await rootBundle.loadString(BuiltInCategoryCatalog.assetPath))
        as Map<String, dynamic>;
    final rows = json['categories'] as List<dynamic>;
    final edited = rows.cast<Map<String, dynamic>>()
        .firstWhere((row) => row['uuid'] == category.uuid);
    edited['primary_name'] = '${category.primaryName} updated';
    edited['primary_label'] = category.labels.firstWhere((label) => label != category.primaryLabel);
    await repository.seedCategories(BuiltInCategoryCatalog.fromJsonString(jsonEncode(json)));
    expect(categories[category.uuid]?['name'], edited['primary_name']);
    expect(categories[category.uuid]?['primary_label'], edited['primary_label']);
    expect(selectedEntries['sample-entry'], category.uuid);
    expect(categoryWrites.any((sql) => sql.toUpperCase().contains('REPLACE')), isFalse);
  });
}
