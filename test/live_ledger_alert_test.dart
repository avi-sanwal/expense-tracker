import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/modules/ingestion/alert_parser.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('notification saves exact INR debit with receipt time only', () async {
    await HeuristicCategoriser.loadFromAsset();
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    final ledgerRows = <Map<String, Object?>>[];
    var legacyInserts = 0;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'insert':
          final insert = RegExp(
            r'^INSERT(?: OR \w+)? INTO "?(\w+)"?\s*\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)',
            caseSensitive: false,
          ).firstMatch(sql);
          if (insert?.group(1) == 'transactions') legacyInserts++;
          if (insert?.group(1) == 'ledger_entries') {
            final columns = insert!.group(2)!.split(',').map(
              (part) => part.replaceAll('"', '').trim(),
            );
            final expressions = insert.group(3)!.split(',');
            final values = List<Object?>.from(args?['arguments'] as List? ?? []);
            var valueIndex = 0;
            ledgerRows.add(Map.fromIterables(columns, expressions.map((part) {
              if (part.trim() == '?') return values[valueIndex++];
              if (part.trim().toUpperCase() == 'NULL') return null;
              throw StateError('Unexpected insert value expression.');
            })));
          }
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });

    final beforeReceipt = DateTime.now();
    final result = await AlertParser.processAndSave(
      'INR 459.51 debited towards SAMPLE HOTEL',
    );
    final afterReceipt = DateTime.now();

    expect(result, isTrue);
    expect(legacyInserts, 0, reason: 'Notification must use the ledger');
    expect(ledgerRows, hasLength(1));
    final row = ledgerRows.single;
    expect(row['minor_units'], isA<int>());
    expect(row['minor_units'], -45951);
    expect(row['currency_code'], 'INR');
    expect(row['currency_precision'], 2);
    expect(row['source'], 'notification');
    expect(row['source_date'], isNull);
    expect(row['source_date_precision'], isNull);
    expect(row['needs_review'], 1);
    expect(row['possible_duplicate'], 0);
    expect(row['selected_treatment'], isNull);
    expect(row['selected_account_id'], isNull);
    expect(row['selected_category_id'], isNull);
    final receipt = DateTime.parse(row['captured_at'] as String);
    expect(receipt.isBefore(beforeReceipt), isFalse);
    expect(receipt.isAfter(afterReceipt), isFalse);
  });

  test('notification storage failure propagates for the app shell to handle', () async {
    await HeuristicCategoriser.loadFromAsset();
    final channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final sql = (call.arguments as Map<Object?, Object?>?)?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'execute':
          return null;
        case 'insert':
          throw StateError('storage failure');
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });

    expect(
      AlertParser.processAndSave('Rs. 10 has been debited to SHOP'),
      throwsA(anything),
    );
  });
}
