import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../../core/logging/app_logger.dart';
import '../categorisation/heuristic_categoriser.dart';

enum AiProvider { gemini, openai }

class AiAdvisorService {
  static const _storage = FlutterSecureStorage();
  static const _keyPrefix = 'byok_api_key_';

  static String _readSuggestion(String body, AiProvider provider) {
    final response = jsonDecode(body);
    if (response is! Map<String, dynamic>) {
      throw const FormatException('Invalid response format');
    }
    final choices = response[provider == AiProvider.gemini ? 'candidates' : 'choices'];
    if (choices is! List || choices.isEmpty || choices.first is! Map<String, dynamic>) {
      throw const FormatException('Invalid response format');
    }
    final choice = choices.first as Map<String, dynamic>;
    final content = choice[provider == AiProvider.gemini ? 'content' : 'message'];
    if (content is! Map<String, dynamic>) {
      throw const FormatException('Invalid response format');
    }
    if (provider == AiProvider.openai) {
      final text = content['content'];
      if (text is String) return text;
      throw const FormatException('Invalid response format');
    }
    final parts = content['parts'];
    if (parts is! List || parts.isEmpty || parts.first is! Map<String, dynamic>) {
      throw const FormatException('Invalid response format');
    }
    final text = (parts.first as Map<String, dynamic>)['text'];
    if (text is String) return text;
    throw const FormatException('Invalid response format');
  }

  static Future<void> saveApiKey(AiProvider provider, String apiKey) async {
    await _storage.write(key: '$_keyPrefix${provider.name}', value: apiKey.trim());
    AppLogger.info('AiAdvisorService', 'Saved ${provider.name} API key to secure storage');
  }

  static Future<String?> getApiKey(AiProvider provider) async {
    return _storage.read(key: '$_keyPrefix${provider.name}');
  }

  static Future<void> clearApiKey(AiProvider provider) async {
    await _storage.delete(key: '$_keyPrefix${provider.name}');
    AppLogger.info('AiAdvisorService', 'Cleared ${provider.name} API key');
  }

  static Future<void> openKeySetupPage(AiProvider provider) async {
    final uri = provider == AiProvider.gemini
        ? Uri.parse('https://aistudio.google.com/api-keys')
        : Uri.parse('https://platform.openai.com/api-keys');
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) {
      AppLogger.error('AiAdvisorService', 'Could not launch external browser for ${provider.name}', error: uri.toString());
    }
  }

  /// Network Call #2 (Optional BYOK): Sends ONLY aggregated category totals + targets—never raw transactions.
  static Future<String> getSpendingSuggestions({
    required AiProvider provider,
    required Map<String, double> categoryTotals,
    required double monthlySpent,
    required double monthlyLimit,
    required double monthlySavings,
  }) async {
    final apiKey = await getApiKey(provider);
    if (apiKey == null || apiKey.isEmpty) {
      AppLogger.warn('AiAdvisorService', 'AI suggestion requested without API key for ${provider.name}');
      return 'No API key configured. Add an optional Gemini or OpenAI key in Settings to enable AI suggestions.';
    }

    final sharedTotals = <String, double>{};
    for (final entry in categoryTotals.entries) {
      if (!entry.value.isFinite || entry.value <= 0) continue;
      final category = HeuristicCategoriser.categoryForSharing(entry.key);
      sharedTotals.update(category, (total) => total + entry.value,
          ifAbsent: () => entry.value);
    }
    final summaryLines = sharedTotals.entries
        .map((e) => '- ${e.key}: ₹${e.value.toStringAsFixed(0)}')
        .join('\n');

    final prompt = '''
You are a concise personal finance coach. Based ONLY on this aggregated monthly summary (INR):
- Monthly Expense Target: ₹${monthlyLimit.toStringAsFixed(0)}
- Current Month Net Spend: ₹${monthlySpent.toStringAsFixed(0)}
- Current Month Savings/SIPs: ₹${monthlySavings.toStringAsFixed(0)}
Category Breakdown:
$summaryLines

Give 3 short, actionable expense management tips tailored to these numbers.
''';

    try {
      if (provider == AiProvider.gemini) {
        final uri = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent',
        );
        final res = await http.post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': apiKey,
          },
          body: jsonEncode({
            'contents': [
              {
                'parts': [
                  {'text': prompt}
                ]
              }
            ]
          }),
        ).timeout(const Duration(seconds: 15));
        if (res.statusCode == 200) {
          final suggestion = _readSuggestion(res.body, provider);
          AppLogger.info('AiAdvisorService', 'Received Gemini suggestions');
          return suggestion;
        }
        AppLogger.error('AiAdvisorService', 'Gemini API error', error: 'HTTP ${res.statusCode}');
        return 'Gemini API error (HTTP ${res.statusCode}). Check Logs in Settings for details.';
      } else {
        final res = await http.post(
          Uri.parse('https://api.openai.com/v1/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $apiKey',
          },
          body: jsonEncode({
            'model': 'gpt-4o-mini',
            'messages': [
              {'role': 'user', 'content': prompt}
            ],
          }),
        ).timeout(const Duration(seconds: 15));
        if (res.statusCode == 200) {
          final suggestion = _readSuggestion(res.body, provider);
          AppLogger.info('AiAdvisorService', 'Received OpenAI suggestions');
          return suggestion;
        }
        AppLogger.error('AiAdvisorService', 'OpenAI API error', error: 'HTTP ${res.statusCode}');
        return 'OpenAI API error (HTTP ${res.statusCode}). Check Logs in Settings for details.';
      }
    } on FormatException {
      AppLogger.error('AiAdvisorService', 'AI request failed', error: 'Invalid response format');
      return 'AI request failed: invalid response format. Check Logs in Settings for details.';
    } on http.ClientException {
      AppLogger.error('AiAdvisorService', 'AI request failed', error: 'Network error');
      return 'AI request failed due to a network error. Check Logs in Settings for details.';
    } on TimeoutException {
      AppLogger.error('AiAdvisorService', 'AI request failed', error: 'Request timed out');
      return 'AI request failed because the request timed out. Check Logs in Settings for details.';
    }
  }
}
