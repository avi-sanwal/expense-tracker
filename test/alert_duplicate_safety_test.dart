import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/modules/ingestion/alert_parser.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.tekartik.sqflite');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final previousFactory = databaseFactoryOrNull;
  var inserted = 0;
  Map<String, Object?>? saved;

  setUpAll(() async {
    await HeuristicCategoriser.loadFromAsset();
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'insert':
          inserted++;
          final columns = sql.substring(sql.indexOf('(') + 1, sql.indexOf(')'))
              .split(',')
              .map((column) => column.trim().replaceAll('"', ''))
              .toList();
          final values = List<Object?>.from(arguments?['arguments'] as List);
          final valueExpressions = RegExp(r'VALUES\s*\(([^)]*)\)', caseSensitive: false)
              .firstMatch(sql)!.group(1)!.split(',');
          var valueIndex = 0;
          saved = Map.fromIterables(columns, valueExpressions.map((expression) {
            if (expression.trim() == '?') return values[valueIndex++];
            if (expression.trim().toUpperCase() == 'NULL') return null;
            throw StateError('Unexpected insert value: $expression');
          }));
          return inserted;
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
  });

  setUp(() {
    inserted = 0;
    saved = null;
  });

  tearDownAll(() {
    messenger.setMockMethodCallHandler(channel, null);
    databaseFactory = previousFactory;
  });

  test('alert is saved once for review without guessed duplicate or category', () async {
    final result = await AlertParser.processAndSave(
      'Rs. 500 has been debited towards Swiggy',
      source: LedgerEntrySource.pastedAlert,
    );

    expect(result, isTrue);
    expect(inserted, 1);
    expect(saved, containsPair('minor_units', -50000));
    expect(saved, containsPair('currency_code', 'INR'));
    expect(saved, containsPair('source', 'pastedAlert'));
    expect(saved, containsPair('merchant_label', 'Swiggy'));
    expect(saved, containsPair('selected_treatment', null));
    expect(saved, containsPair('selected_account_id', null));
    expect(saved, containsPair('selected_category_id', null));
    expect(saved, containsPair('needs_review', 1));
    expect(saved, containsPair('possible_duplicate', 0));
    expect(saved, containsPair('source_date', null));
    expect(saved!['captured_at'], isNotNull);
  });

  test('ambiguous direction is saved for review without a signed amount', () async {
    final result = await AlertParser.processAndSave('Rs. 500 paid at Swiggy');

    expect(result, isTrue);
    expect(inserted, 1);
    expect(saved, containsPair('minor_units', null));
    expect(saved, containsPair('source', 'notification'));
    expect(saved, containsPair('merchant_label', 'Swiggy'));
    expect(saved, containsPair('needs_review', 1));
    expect(saved, containsPair('possible_duplicate', 0));
  });

  test('VPA text is not stored as an alert merchant label', () async {
    await AlertParser.processAndSave(
      'Rs. 500 has been debited to john.doe@okhdfcbank',
      source: LedgerEntrySource.pastedAlert,
    );

    expect(saved, containsPair('merchant_label', 'Notification Entry'));
  });

  test('non-transaction text returns false without writing', () async {
    final savedResult = await AlertParser.processAndSave('Your OTP is 123456');

    expect(savedResult, isFalse);
    expect(inserted, 0);
  });
}
