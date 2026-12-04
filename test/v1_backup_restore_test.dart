import 'dart:io';

import 'package:expense_log_app/core/db/v1_backup_restore.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'v1_backup_test.dart' show readBackup, sampleBackup;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('replaces the graph atomically and rolls back a failed entry insert', () async {
    final catalog = BuiltInCategoryCatalog.fromJsonString(
      File(BuiltInCategoryCatalog.assetPath).readAsStringSync(),
    );
    final graph = sampleBackup();
    final privateCategory = (graph['categories'] as List).single as Map;
    privateCategory['name'] = '  Music lessons  ';
    privateCategory['primary_label'] = '  Family  ';
    privateCategory['reporting_label_override'] = '  Local label  ';
    (graph['accounts'] as List).add({
      'id': 'account-2', 'type': 'investment', 'currency': 'INR',
      'institution': null, 'alias': 'Investment', 'suffix': null,
    });
    final entry = (graph['entries'] as List).single as Map;
    entry['selected_treatment'] = 'transfer';
    entry['selected_category_id'] = null;
    entry['category_override'] = true;
    entry['confirmed_savings_counterparty_id'] = 'account-2';
    final reviewEntry = Map<String, Object?>.from(entry.cast<String, Object?>())
      ..['id'] = 'entry-review'
      ..['selected_treatment'] = 'expense'
      ..['category_override'] = false
      ..['category_needs_review'] = true
      ..['confirmed_savings_counterparty_id'] = null;
    (graph['entries'] as List).insert(0, reviewEntry);
    final builtIn = catalog.categories.first;
    (graph['categories'] as List).add({
      'id': builtIn.uuid, 'name': 'Old built-in name', 'primary_label': 'Old label',
      'reporting_label_override': 'Local label', 'is_builtin': true,
    });
    final backup = await readBackup(graph);
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final committed = <String>['old graph'];
    List<String>? pending;
    var failEntry = true;
    var failRule = true;
    var ruleReads = 0;
    var hasCurrentSchema = true;
    var nextId = 0;
    final categoryInserts = <List<Object?>>[];
    final categoryUpdates = <List<Object?>>[];
    final accountRows = <String, Map<String, Object?>>{};
    Map<String, Object?>? entryRow;
    Map<String, Object?>? reviewEntryRow;
    var counterpartyWrites = 0;
    String? preferenceSql;
    List<Object?>? preferenceValues;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'openDatabase': return {'id': 1};
        case 'closeDatabase': return null;
        case 'execute':
          if (sql.startsWith('BEGIN')) { pending = List.of(committed); return {'transactionId': ++nextId}; }
          if (sql.startsWith('ROLLBACK')) { pending = null; return null; }
          if (sql.startsWith('COMMIT')) { committed..clear()..addAll(pending!); pending = null; return null; }
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.startsWith('PRAGMA table_info')) return [
            {'name': 'id'},
            if (hasCurrentSchema) ...[
              {'name': 'confirmed_savings_counterparty_id'},
              {'name': 'automatic_category_id'},
              {'name': 'category_override'},
              {'name': 'category_needs_review'},
            ],
          ];
          if (sql.contains('FROM ledger_category_rules')) {
            ruleReads++;
            return <Map<String, Object?>>[];
          }
          if (sql.contains('FROM ledger_entries')) return [entryRow!];
          if (sql.contains('FROM ledger_accounts')) {
            final values = List<Object?>.from(args?['arguments'] as List? ?? []);
            return [accountRows[values.first]!];
          }
          if (sql.contains('FROM ledger_duplicate_reviews') || sql.contains('FROM ledger_transfers')) {
            return <Map<String, Object?>>[];
          }
          throw StateError('Unexpected query');
        case 'update':
          if (sql.startsWith('UPDATE ledger_categories')) {
            if (sql.contains('reporting_label_override')) {
              categoryUpdates.add(List<Object?>.from(args?['arguments'] as List? ?? []));
              return 1;
            }
            return 0;
          }
          if (sql.startsWith('UPDATE ledger_entries') && sql.contains('confirmed_savings_counterparty_id')) {
            final values = List<Object?>.from(args?['arguments'] as List? ?? []);
            expect(values, ['account-2', 'entry-1']);
            counterpartyWrites++;
            return 1;
          }
          if (sql.startsWith('DELETE FROM')) { pending!.add(sql); return 1; }
          if (sql.startsWith('UPDATE targets') || sql.startsWith('UPDATE app_preferences')) {
            if (sql.startsWith('UPDATE app_preferences')) {
              preferenceSql = sql;
              preferenceValues = List<Object?>.from(args?['arguments'] as List? ?? []);
            }
            pending!.add(sql);
            return 1;
          }
          throw StateError('Unexpected update');
        case 'insert':
          if (failRule && sql.contains('INTO ledger_category_rules')) {
            throw PlatformException(code: 'sqlite_error', message: 'sample failure');
          }
          if (failEntry && sql.contains('INTO ledger_entries')) {
            throw PlatformException(code: 'sqlite_error', message: 'sample failure');
          }
          if (sql.contains('INTO ledger_categories')) {
            categoryInserts.add(List<Object?>.from(args?['arguments'] as List? ?? []));
          }
          if (sql.contains('INTO ledger_entries') || sql.contains('INTO ledger_accounts')) {
            final columns = RegExp(r'\(([^)]+)\)').firstMatch(sql)!.group(1)!
                .split(',').map((part) => part.trim()).toList();
            final expressions = RegExp(r'VALUES\s*\(([^)]+)\)', caseSensitive: false)
                .firstMatch(sql)!.group(1)!.split(',');
            final values = List<Object?>.from(args?['arguments'] as List? ?? []);
            var index = 0;
            final row = <String, Object?>{};
            for (var i = 0; i < columns.length; i++) {
              row[columns[i]] = expressions[i].trim() == '?' ? values[index++] : null;
            }
            if (sql.contains('INTO ledger_entries')) {
              entryRow = row;
              if (row['id'] == 'entry-review') reviewEntryRow = row;
            } else {
              accountRows[row['id'] as String] = row;
            }
          }
          pending!.add(sql);
          return 1;
      }
      throw StateError('Unexpected database operation');
    });
    final db = await openDatabase('/sample/restore.db');
    addTearDown(() async {
      await db.close();
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
    await expectLater(replaceV1Backup(db, backup, catalog), throwsA(isA<DatabaseException>()));
    expect(committed, ['old graph']);
    failRule = false;
    await expectLater(replaceV1Backup(db, backup, catalog), throwsA(isA<DatabaseException>()));
    expect(committed, ['old graph']);
    hasCurrentSchema = false;
    await expectLater(replaceV1Backup(db, backup, catalog), throwsStateError);
    expect(committed, ['old graph']);
    hasCurrentSchema = true;
    failEntry = false;
    ruleReads = 0;
    categoryInserts.clear();
    categoryUpdates.clear();
    await replaceV1Backup(db, backup, catalog);
    expect(ruleReads, 0, reason: 'Restoring rules must not repeatedly read the growing rule table.');
    expect(committed.where((sql) => sql.contains('INSERT INTO ledger_category_rules')),
        hasLength(backup.categoryRules.length));
    expect(committed.where((sql) => sql.contains('INSERT INTO ledger_entries')), hasLength(2));
    expect(committed.any((sql) => sql.startsWith('UPDATE targets')), isTrue);
    expect(committed.any((sql) => sql.startsWith('UPDATE app_preferences')), isTrue);
    final seeded = categoryInserts.singleWhere((values) => values.contains(builtIn.uuid));
    final savedPrivate = categoryInserts.singleWhere((values) => values.contains(privateCategory['id']));
    expect(savedPrivate, containsAll(['Music lessons', 'Family', 'Local label']));
    expect(seeded, containsAll([builtIn.primaryName, builtIn.primaryLabel]));
    expect(seeded, isNot(contains('Old built-in name')));
    expect(categoryUpdates.single, containsAll([builtIn.uuid, 'Local label']));
    expect(entryRow!['automatic_category_id'], entry['automatic_category_id']);
    expect(entryRow!['category_override'], 1);
    expect(entryRow!['selected_category_id'], isNull);
    expect(reviewEntryRow!['category_needs_review'], 1);
    expect(counterpartyWrites, 1);
    for (final column in ['telemetry_endpoint', 'merchant_lookup_choice', 'merchant_share_choice']) {
      expect(preferenceSql, matches(RegExp('"?$column"?\\s*=\\s*NULL\\b', caseSensitive: false)));
    }
    expect(preferenceSql, isNot(contains('setup_completed')));
    expect(preferenceSql, isNot(contains('assistance_choice')));
    expect(preferenceValues, isEmpty);
  });
}
