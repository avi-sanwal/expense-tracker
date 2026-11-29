import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import '../../models/transaction_item.dart';

class CategorisationResult {
  final TransactionType type;
  final String category;
  final bool needsReview;

  const CategorisationResult({
    required this.type,
    required this.category,
    required this.needsReview,
  });
}

class RuleConfig {
  final List<String> categories;
  final List<String> negativeFilterPhrases;
  final List<String> transferKeywords;
  final List<String> savingsKeywords;
  final List<String> refundKeywords;
  final List<String> genericMarketplaces;
  final Map<String, List<String>> categoryKeywords;

  const RuleConfig({
    required this.categories,
    required this.negativeFilterPhrases,
    required this.transferKeywords,
    required this.savingsKeywords,
    required this.refundKeywords,
    required this.genericMarketplaces,
    required this.categoryKeywords,
  });

  factory RuleConfig.fromJson(Map<String, dynamic> json) {
    final rawCats = json['category_keywords'] as Map<String, dynamic>;
    return RuleConfig(
      categories: List<String>.from(json['categories'] as List),
      negativeFilterPhrases: List<String>.from(json['negative_filter_phrases'] as List),
      transferKeywords: List<String>.from(json['transfer_keywords'] as List),
      savingsKeywords: List<String>.from(json['savings_keywords'] as List),
      refundKeywords: List<String>.from(json['refund_keywords'] as List),
      genericMarketplaces: List<String>.from(json['generic_marketplaces'] as List),
      categoryKeywords: rawCats.map((k, v) => MapEntry(k, List<String>.from(v as List))),
    );
  }
}

class HeuristicCategoriser {
  static RuleConfig? _config;

  static Future<void> loadFromAsset([String assetPath = 'assets/rules/categorisation_rules.json']) async {
    final raw = await rootBundle.loadString(assetPath);
    loadFromJsonString(raw);
  }

  static void loadFromJsonString(String jsonStr) {
    _config = RuleConfig.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>);
  }

  static RuleConfig get _rules {
    final cfg = _config;
    if (cfg == null) {
      throw StateError('HeuristicCategoriser not initialized. Call loadFromAsset() first.');
    }
    return cfg;
  }

  static List<String> get categories => _rules.categories;

  static String categoryForSharing(String category) =>
      categories.contains(category) ? category : 'Other';

  static bool _matchesKeyword(String text, String keyword) {
    final pattern = RegExp(
      r'(^|[^a-z0-9])' + RegExp.escape(keyword.toLowerCase()) + r'(?=$|[^a-z0-9])',
    );
    return pattern.hasMatch(text);
  }

  static bool isNonTransactionAlert(String rawText) {
    final lower = rawText.toLowerCase();
    return _rules.negativeFilterPhrases.any((phrase) => _matchesKeyword(lower, phrase));
  }

  static TransactionType classifyType(String text) {
    final lower = text.toLowerCase();
    if (_rules.transferKeywords.any((keyword) => _matchesKeyword(lower, keyword))) return TransactionType.transfer;
    if (_rules.savingsKeywords.any((keyword) => _matchesKeyword(lower, keyword))) return TransactionType.savings;
    if (_rules.refundKeywords.any((keyword) => _matchesKeyword(lower, keyword))) return TransactionType.refund;
    return TransactionType.expense;
  }

  static CategorisationResult categorize(String merchantOrText, Map<String, String> learnedRules) {
    final lower = merchantOrText.toLowerCase();
    final txType = classifyType(merchantOrText);

    if (txType == TransactionType.transfer) {
      return const CategorisationResult(type: TransactionType.transfer, category: 'Transfer / Ignore', needsReview: false);
    }
    if (txType == TransactionType.savings) {
      return const CategorisationResult(type: TransactionType.savings, category: 'Savings & SIP', needsReview: false);
    }

    // Tier 1: User-learned local DB rules
    for (final entry in learnedRules.entries) {
      if (entry.key.isNotEmpty && _matchesKeyword(lower, entry.key)) {
        return CategorisationResult(type: txType, category: entry.value, needsReview: false);
      }
    }

    // Tier 2: Bundled JSON resource rules
    for (final entry in _rules.categoryKeywords.entries) {
      if (entry.value.any((keyword) => _matchesKeyword(lower, keyword))) {
        final isGeneric = _rules.genericMarketplaces.any((keyword) => _matchesKeyword(lower, keyword));
        return CategorisationResult(type: txType, category: entry.key, needsReview: isGeneric);
      }
    }

    return CategorisationResult(type: txType, category: 'Other', needsReview: true);
  }

  static String extractLocalKeyword(String merchant) {
    final cleaned = merchant.toLowerCase().replaceAll(RegExp(r'[^a-z\s]'), ' ').trim();
    final words = cleaned.split(RegExp(r'\s+')).where(
      (w) => w.length >= 3 && !['paid', 'order', 'bill', 'india', 'pay', 'from', 'the', 'vpa'].contains(w),
    );
    return words.isNotEmpty ? words.first : cleaned;
  }

  static String? scrubForAnalytics(String merchant) {
    final lower = merchant.toLowerCase();
    if (lower.contains('@') || lower.contains('vpa')) return null;

    for (final keywords in _rules.categoryKeywords.values) {
      for (final kw in keywords) {
        if (_matchesKeyword(lower, kw)) return kw;
      }
    }
    return 'custom_merchant';
  }
}
