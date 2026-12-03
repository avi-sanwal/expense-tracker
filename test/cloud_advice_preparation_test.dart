import 'dart:convert';

import 'package:expense_log_app/modules/ai_advisor/ai_advisor_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prepares the exact signed public aggregates without touching keys or network', () async {
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var secureCalls = 0;
    var networkCalls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async { secureCalls++; return null; });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const currency = (currencyCode: 'INR', currencyPrecision: 2);
    final prepared = await http.runWithClient(
      () => AiAdvisorService.prepareSpendingSuggestions(
        provider: AiProvider.gemini,
        monthlyExpensesByCurrency: {currency: BigInt.from(-5000)},
        categoryTotalsByCurrency: {currency: {
          'Food & Dining': BigInt.from(3000),
          'PRIVATE merchant account reference': BigInt.from(-8000),
        }},
        monthlyTargetPaise: BigInt.from(100000),
      ),
      () => MockClient((_) async { networkCalls++; return http.Response('', 500); }),
    );
    expect(prepared.prompt, contains('INR: -₹50'));
    expect(prepared.provider, AiProvider.gemini);
    expect(prepared.prompt, contains('Amounts are net of linked refunds.'));
    expect(prepared.prompt, contains('INR / Other: -₹80'));
    expect(prepared.prompt, contains('INR / Food & Dining: ₹30'));
    expect(prepared.prompt, isNot(contains('PRIVATE')));
    expect(prepared.prompt, isNot(contains('merchant account reference')));
    expect(prepared.prompt, contains('INR expense target: ₹1,000'));
    expect(secureCalls, 0);
    expect(networkCalls, 0);
  });

  test('each prepared value sends its exact prompt only to its bound provider', () async {
    FlutterSecureStorage.setMockInitialValues({
      'byok_api_key_gemini': 'sample-key', 'byok_api_key_openai': 'sample-key',
    });
    for (final provider in AiProvider.values) {
      final prepared = await AiAdvisorService.prepareSpendingSuggestions(
        provider: provider, monthlyExpensesByCurrency: const {},
        categoryTotalsByCurrency: const {}, monthlyTargetPaise: null,
      );
      String? sentPrompt;
      String? host;
      final result = await http.runWithClient(
        () => AiAdvisorService.sendPreparedSpendingSuggestions(prepared: prepared),
        () => MockClient((request) async {
          host = request.url.host;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (provider == AiProvider.gemini) {
            final contents = body['contents'] as List;
            final parts = (contents.single as Map<String, dynamic>)['parts'] as List;
            sentPrompt = (parts.single as Map<String, dynamic>)['text'] as String;
            return http.Response('{"candidates":[{"content":{"parts":[{"text":"Sample advice"}]}}]}', 200);
          }
          final messages = body['messages'] as List;
          sentPrompt = (messages.single as Map<String, dynamic>)['content'] as String;
          return http.Response('{"choices":[{"message":{"content":"Sample advice"}}]}', 200);
        }),
      );
      expect(result, 'Sample advice');
      expect(host, provider == AiProvider.gemini ? 'generativelanguage.googleapis.com' : 'api.openai.com');
      expect(prepared.provider, provider);
      expect(sentPrompt, prepared.prompt);
    }
  });

  test('rejects invalid currency text without returning it in an error', () async {
    const currency = (currencyCode: 'PRIVATE SOURCE', currencyPrecision: 2);
    await expectLater(
      AiAdvisorService.prepareSpendingSuggestions(
        provider: AiProvider.openai,
        monthlyExpensesByCurrency: {currency: BigInt.one},
        categoryTotalsByCurrency: const {}, monthlyTargetPaise: null,
      ),
      throwsA(isA<FormatException>().having((error) => error.toString(),
          'message', 'FormatException: Invalid report currency.')),
    );
  });
}
