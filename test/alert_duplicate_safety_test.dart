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
          if (sql.contains('FROM transactions')) {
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
  });

  tearDownAll(() {
    messenger.setMockMethodCallHandler(channel, null);
    databaseFactory = previousFactory;
  });

  test('a different purchase with the same amount is saved', () async {
    await AlertParser.processAndSave('Rs. 500 paid at New Shop');

    expect(inserted, 1, reason: 'an unrelated same-amount purchase must not be discarded');
    expect(updated, 0);
  });

  test('an order alert does not overwrite an unrelated review transaction', () async {
    reviewCandidate = true;

    await AlertParser.processAndSave('Rs. 500 ordered: New Shop order confirmed');

    expect(updated, 0, reason: 'an amount match does not identify the same purchase');
    expect(inserted, 1, reason: 'the order alert should be retained for review');
  });
}
