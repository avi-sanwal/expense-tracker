import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../core/logging/app_logger.dart';
import '../categories/built_in_category_catalog.dart';
import '../reports/ledger_spending_report.dart';
import '../../ui/format_ledger_money.dart';

enum AiProvider { gemini, openai }

final class PreparedSpendingAdvice {
  const PreparedSpendingAdvice._(this.provider, this.prompt);

  final AiProvider provider;
  final String prompt;
}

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

  static int _compareCurrency(
    LedgerReportCurrency first,
    LedgerReportCurrency second,
  ) {
    final codeOrder = first.currencyCode.compareTo(second.currencyCode);
    return codeOrder != 0
        ? codeOrder
        : first.currencyPrecision.compareTo(second.currencyPrecision);
  }

  static String _currencyLabel(LedgerReportCurrency currency) =>
      currency.currencyCode == 'INR' && currency.currencyPrecision == 2
          ? 'INR'
          : '${currency.currencyCode} (${currency.currencyPrecision} decimals)';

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

  /// Prepares the exact prompt without reading a provider key or sending data.
  static Future<PreparedSpendingAdvice> prepareSpendingSuggestions({
    required AiProvider provider,
    required Map<LedgerReportCurrency, BigInt> monthlyExpensesByCurrency,
    required Map<LedgerReportCurrency, Map<String, BigInt>>
        categoryTotalsByCurrency,
    required BigInt? monthlyTargetPaise,
  }) async {
    late final BuiltInCategoryCatalog catalog;
    try {
      catalog = await BuiltInCategoryCatalog.loadFromAsset();
    } on FlutterError {
      throw const FormatException('Could not load report category labels.');
    } on FormatException {
      throw const FormatException('Could not load report category labels.');
    }
    final publicCategoryLabels = catalog.groups.map((group) => group.name).toSet();
    final sharedTotals = <LedgerReportCurrency, Map<String, BigInt>>{};
    for (final currencyEntry in categoryTotalsByCurrency.entries) {
      final currencyTotals = sharedTotals.putIfAbsent(
        currencyEntry.key,
        () => <String, BigInt>{},
      );
      for (final categoryEntry in currencyEntry.value.entries) {
        final label = publicCategoryLabels.contains(categoryEntry.key)
            ? categoryEntry.key
            : 'Other';
        currencyTotals.update(
          label,
          (total) => total + categoryEntry.value,
          ifAbsent: () => categoryEntry.value,
        );
      }
    }
    final currencies = <LedgerReportCurrency>{
      ...monthlyExpensesByCurrency.keys,
      ...sharedTotals.keys,
    }.toList()
      ..sort(_compareCurrency);
    for (final currency in currencies) {
      if (currency.currencyCode.length != 3 ||
          !RegExp(r'^[A-Z]{3}$').hasMatch(currency.currencyCode) ||
          currency.currencyPrecision < 0 || currency.currencyPrecision > 4) {
        throw const FormatException('Invalid report currency.');
      }
    }
    final expenseLines = currencies.map((currency) {
      final total = monthlyExpensesByCurrency[currency] ?? BigInt.zero;
      return '- ${_currencyLabel(currency)}: '
          '${formatLedgerMinorUnits(total, currency)}';
    }).toList();
    final categoryLines = <String>[];
    for (final currency in currencies) {
      final totals = sharedTotals[currency] ?? const <String, BigInt>{};
      final categories = totals.entries
          .where((entry) => entry.value != BigInt.zero)
          .toList()
        ..sort((first, second) => first.key.compareTo(second.key));
      categoryLines.addAll(categories.map((entry) =>
          '- ${_currencyLabel(currency)} / ${entry.key}: '
          '${formatLedgerMinorUnits(entry.value, currency)}'));
    }
    final targetLine = monthlyTargetPaise == null
        ? ''
        : '\nINR expense target: '
            '${formatLedgerMinorUnits(monthlyTargetPaise, (currencyCode: 'INR', currencyPrecision: 2))}';

    final prompt = '''
You are a concise personal finance coach. Use only these aggregated facts and do not infer missing amounts, categories, or periods.
Amounts are net of linked refunds.
Confirmed expenses:
${expenseLines.isEmpty ? '- No confirmed expenses recorded' : expenseLines.join('\n')}$targetLine
Confirmed expenses by public category:
${categoryLines.isEmpty ? '- No confirmed expense categories recorded' : categoryLines.join('\n')}

Give 3 short, actionable expense tips based on these numbers.
''';

    return PreparedSpendingAdvice._(provider, prompt);
  }

  /// Sends exact aggregate totals and public built-in category labels only.
  static Future<String> getSpendingSuggestions({
    required AiProvider provider,
    required Map<LedgerReportCurrency, BigInt> monthlyExpensesByCurrency,
    required Map<LedgerReportCurrency, Map<String, BigInt>> categoryTotalsByCurrency,
    required BigInt? monthlyTargetPaise,
  }) async {
    final apiKey = await getApiKey(provider);
    if (apiKey == null || apiKey.isEmpty) return _missingKey(provider);
    late final PreparedSpendingAdvice prepared;
    try {
      prepared = await prepareSpendingSuggestions(
        provider: provider,
        monthlyExpensesByCurrency: monthlyExpensesByCurrency,
        categoryTotalsByCurrency: categoryTotalsByCurrency,
        monthlyTargetPaise: monthlyTargetPaise,
      );
    } on FormatException {
      AppLogger.error('AiAdvisorService', 'Could not prepare spending advice');
      return 'Could not prepare spending advice. Try again.';
    }
    return _sendPrepared(prepared, apiKey);
  }

  /// Sends the previously prepared prompt after the caller obtains consent.
  static Future<String> sendPreparedSpendingSuggestions({
    required PreparedSpendingAdvice prepared,
  }) async {
    final provider = prepared.provider;
    final apiKey = await getApiKey(provider);
    if (apiKey == null || apiKey.isEmpty) return _missingKey(provider);
    return _sendPrepared(prepared, apiKey);
  }

  static String _missingKey(AiProvider provider) {
    AppLogger.warn('AiAdvisorService', 'AI suggestion requested without API key for ${provider.name}');
    return 'No API key configured. Add an optional Gemini or OpenAI key in Settings to enable AI suggestions.';
  }

  static Future<String> _sendPrepared(
    PreparedSpendingAdvice prepared, String apiKey,
  ) async {
    final provider = prepared.provider;
    final prompt = prepared.prompt;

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
