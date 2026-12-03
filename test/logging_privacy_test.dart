import 'package:expense_log_app/core/logging/app_logger.dart';
import 'package:expense_log_app/core/telemetry_config.dart';
import 'package:expense_log_app/modules/ai_advisor/ai_advisor_service.dart';
import 'package:expense_log_app/modules/analytics/analytics_service.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/modules/ingestion/alert_parser.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const databaseChannel = MethodChannel('com.tekartik.sqflite');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final previousFactory = databaseFactoryOrNull;

  setUpAll(() async {
    await HeuristicCategoriser.loadFromAsset();
    FlutterSecureStorage.setMockInitialValues({
      'byok_api_key_gemini': 'sample-gemini-key',
      'byok_api_key_openai': 'sample-openai-key',
    });
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences')) {
            return [{'setup_completed': 1, 'setup_step': 'welcome',
              'telemetry_endpoint': TelemetryConfig.endpoint?.toString()}];
          }
          if (sql.contains('FROM analytics_queue')) {
            return [
              {
                'id': 1,
                'transaction_id': 42,
                'predicted_category': 'Other',
                'corrected_category': 'Food',
              }
            ];
          }
          return <Map<String, Object?>>[];
        case 'insert':
          return 1;
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
  });

  setUp(AppLogger.clear);

  tearDownAll(() {
    messenger.setMockMethodCallHandler(databaseChannel, null);
    databaseFactory = previousFactory;
  });

  test('alert save result and diagnostics omit merchant and amount', () async {
    final result = await AlertParser.processAndSave('Rs. 731 paid at PRIVATE SHOP');

    expect(result, isTrue);
    final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
    expect(logs, isNot(contains('PRIVATE SHOP')));
    expect(logs, isNot(contains('731')));
  });

  if (TelemetryConfig.endpoint != null) {
    test('analytics failure diagnostics omit response body', () async {
      await http.runWithClient(
        AnalyticsService.syncPending,
        () => MockClient((_) async => http.Response('sample-private-response', 503)),
      );

      final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
      expect(logs, contains('HTTP 503'));
      expect(logs, isNot(contains('sample-private-response')));
    });

    test('analytics network failures omit exception details', () async {
      await http.runWithClient(
        AnalyticsService.syncPending,
        () => MockClient((_) async => throw http.ClientException(
          'sample-private-exception',
          Uri.parse('https://example.com/?token=sample-secret'),
        )),
      );

      final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
      expect(logs, contains('Network error'));
      expect(logs, isNot(contains('sample-secret')));
      expect(logs, isNot(contains('sample-private-exception')));
    });
  }

  for (final provider in AiProvider.values) {
    test('${provider.name} accepts a valid suggestion response', () async {
      final body = provider == AiProvider.gemini
          ? '{"candidates":[{"content":{"parts":[{"text":"Sample advice"}]}}]}'
          : '{"choices":[{"message":{"content":"Sample advice"}}]}';
      final result = await http.runWithClient(
        () => AiAdvisorService.getSpendingSuggestions(
          provider: provider,
          monthlyExpensesByCurrency: const {},
          categoryTotalsByCurrency: const {},
          monthlyTargetPaise: BigInt.from(10000),
        ),
        () => MockClient((_) async => http.Response(body, 200)),
      );
      expect(result, 'Sample advice');
    });

    test('${provider.name} failure diagnostics omit response body', () async {
      final result = await http.runWithClient(
        () => AiAdvisorService.getSpendingSuggestions(
          provider: provider,
          monthlyExpensesByCurrency: const {},
          categoryTotalsByCurrency: const {},
          monthlyTargetPaise: BigInt.from(10000),
        ),
        () => MockClient((_) async => http.Response('sample-private-response', 503)),
      );

      expect(result, contains('HTTP 503'));
      final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
      expect(logs, contains('HTTP 503'));
      expect(logs, isNot(contains('sample-private-response')));
    });

    test('${provider.name} malformed response omits body from errors', () async {
      final result = await http.runWithClient(
        () => AiAdvisorService.getSpendingSuggestions(
          provider: provider,
          monthlyExpensesByCurrency: const {},
          categoryTotalsByCurrency: const {},
          monthlyTargetPaise: BigInt.from(10000),
        ),
        () => MockClient((_) async => http.Response('sample-private-response', 200)),
      );

      final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
      expect(result, contains('failed'));
      expect(result, isNot(contains('sample-private-response')));
      expect(logs, isNot(contains('sample-private-response')));
    });

    test('${provider.name} rejects a valid JSON response with the wrong shape', () async {
      final malformedBodies = provider == AiProvider.gemini
          ? ['["sample-private-response"]', '{"candidates":[]}', '{"candidates":[{"content":{"parts":[{}]}}]}']
          : ['["sample-private-response"]', '{"choices":[]}', '{"choices":[{"message":{"content":42}}]}'];
      for (final body in malformedBodies) {
        final result = await http.runWithClient(
          () => AiAdvisorService.getSpendingSuggestions(
            provider: provider,
            monthlyExpensesByCurrency: const {},
            categoryTotalsByCurrency: const {},
            monthlyTargetPaise: BigInt.from(10000),
          ),
          () => MockClient((_) async => http.Response(body, 200)),
        );

        final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
        expect(result, contains('failed'));
        expect(result, contains('invalid response'));
        expect(result, isNot(contains('sample-private-response')));
        expect(logs, isNot(contains('sample-private-response')));
      }
    });

    test('${provider.name} network failures omit exception details', () async {
      final result = await http.runWithClient(
        () => AiAdvisorService.getSpendingSuggestions(
          provider: provider,
          monthlyExpensesByCurrency: const {},
          categoryTotalsByCurrency: const {},
          monthlyTargetPaise: BigInt.from(10000),
        ),
        () => MockClient((_) async => throw http.ClientException(
              'sample-private-exception',
              Uri.parse('https://example.com/?token=sample-secret'),
            )),
      );

      final logs = AppLogger.entries.map((entry) => entry.formatLine()).join('\n');
      expect(result, contains('failed'));
      expect(result, isNot(contains('sample-secret')));
      expect(result, isNot(contains('sample-private-exception')));
      expect(logs, isNot(contains('sample-secret')));
      expect(logs, isNot(contains('sample-private-exception')));
    });
  }
}
