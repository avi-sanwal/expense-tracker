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
    expect(prepared.prompt, contains('Amounts are net of linked refunds.'));
    expect(prepared.prompt, contains('INR / Other: -₹80'));
    expect(prepared.prompt, contains('INR / Food & Dining: ₹30'));
    expect(prepared.prompt, isNot(contains('PRIVATE')));
    expect(prepared.prompt, isNot(contains('merchant account reference')));
    expect(prepared.prompt, contains('INR expense target: ₹1,000'));
    expect(secureCalls, 0);
    expect(networkCalls, 0);
  });

  test('sending a prepared value uses the exact previewed prompt', () async {
    FlutterSecureStorage.setMockInitialValues({'byok_api_key_gemini': 'sample-key'});
    final prepared = await AiAdvisorService.prepareSpendingSuggestions(
      monthlyExpensesByCurrency: const {}, categoryTotalsByCurrency: const {},
      monthlyTargetPaise: null,
    );
    String? sentPrompt;
    final result = await http.runWithClient(
      () => AiAdvisorService.sendPreparedSpendingSuggestions(provider: AiProvider.gemini, prepared: prepared),
      () => MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final contents = body['contents'] as List;
        final parts = (contents.single as Map<String, dynamic>)['parts'] as List;
        sentPrompt = (parts.single as Map<String, dynamic>)['text'] as String;
        return http.Response('{"candidates":[{"content":{"parts":[{"text":"Sample advice"}]}}]}', 200);
      }),
    );
    expect(result, 'Sample advice');
    expect(sentPrompt, prepared.prompt);
  });

  test('rejects invalid currency text without returning it in an error', () async {
    const currency = (currencyCode: 'PRIVATE SOURCE', currencyPrecision: 2);
    await expectLater(
      AiAdvisorService.prepareSpendingSuggestions(
        monthlyExpensesByCurrency: {currency: BigInt.one},
        categoryTotalsByCurrency: const {}, monthlyTargetPaise: null,
      ),
      throwsA(isA<FormatException>().having((error) => error.toString(),
          'message', 'FormatException: Invalid report currency.')),
    );
  });
}
