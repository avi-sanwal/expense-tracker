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
  var updated = 0;
  var reviewCandidate = false;
  var hasCandidate = true;
  var modelRuleEnabled = false;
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
          if (sql == 'PRAGMA user_version') return [{'user_version': 4}];
          if (modelRuleEnabled && sql.contains('FROM learned_rules')) {
            return [
              {
                'keyword': 'blue finch',
                'category': 'Shopping',
                'origin': 'model_generated',
              },
            ];
          }
          if (sql.contains('FROM transactions')) {
            if (!hasCandidate) return <Map<String, Object?>>[];
            if (sql.contains('needs_review') && !reviewCandidate) return <Map<String, Object?>>[];
            final values = arguments?['arguments'] as List? ?? [];
            if (sql.contains('merchant') && !values.contains('Existing Shop')) {
              return <Map<String, Object?>>[];
            }
            return [
              {
                'id': 1,
                'amount': 500.0,
                'type': 'expense',
                'merchant': 'Existing Shop',
                'source': 'manual',
                'timestamp': DateTime.now().toIso8601String(),
                'auto_category': 'Other',
                'final_category': 'Other',
                'is_corrected': 0,
                'needs_review': 1,
              }
            ];
          }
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
          return inserted + 1;
        case 'update':
          updated++;
          return 1;
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
  });

  setUp(() {
    inserted = 0;
    updated = 0;
    reviewCandidate = false;
    hasCandidate = true;
    modelRuleEnabled = false;
    saved = null;
  });

  tearDownAll(() {
    messenger.setMockMethodCallHandler(channel, null);
    databaseFactory = previousFactory;
  });

  test('a different purchase with the same amount is saved', () async {
    final result = await AlertParser.processAndSave('Rs. 500 paid at Swiggy', source: 'alert');

    expect(result, startsWith('Logged '), reason: result);
    expect(inserted, 1, reason: 'an unrelated same-amount purchase must not be discarded');
    expect(updated, 0);
    expect(saved, containsPair('amount', 500.0));
    expect(saved, containsPair('merchant', 'Swiggy'));
    expect(saved, containsPair('source', 'alert'));
    expect(saved, containsPair('type', 'expense'));
    expect(saved, containsPair('needs_review', 0));
    expect(saved, containsPair('possible_duplicate', 1));
    expect(DateTime.tryParse(saved!['timestamp'] as String), isNotNull);
  });

  test('an order alert does not overwrite an unrelated review transaction', () async {
    reviewCandidate = true;

    final result = await AlertParser.processAndSave('Rs. 500 paid at New Shop on 29 Nov. Order confirmed');

    expect(result, startsWith('Logged '), reason: result);
    expect(updated, 0, reason: 'an amount match does not identify the same purchase');
    expect(inserted, 1, reason: 'the order alert should be retained for review');
    expect(saved, containsPair('merchant', 'New Shop'));
    expect(saved, containsPair('needs_review', 1));
    expect(saved, containsPair('possible_duplicate', 1));
  });

  test('an alert without a same-amount candidate is not flagged', () async {
    hasCandidate = false;

    final result = await AlertParser.processAndSave('Rs. 500 paid at Swiggy');

    expect(result, startsWith('Logged '), reason: result);
    expect(inserted, 1);
    expect(saved, containsPair('merchant', 'Swiggy'));
    expect(saved, containsPair('needs_review', 0));
    expect(saved, containsPair('possible_duplicate', 0));
  });

  test('a saved model rule applies to a later alert and keeps it in review', () async {
    modelRuleEnabled = true;
    hasCandidate = false;

    await AlertParser.processAndSave('Rs. 500 paid at Blue-Finch');

    expect(saved, containsPair('final_category', 'Shopping'));
    expect(saved, containsPair('needs_review', 1));
  });
}
