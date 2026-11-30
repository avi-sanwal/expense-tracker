import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import '../../models/category_rule.dart';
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

  static Map<String, List<String>> get prebuiltCategoryKeywords => Map.unmodifiable({
    for (final entry in _rules.categoryKeywords.entries)
      entry.key: List<String>.unmodifiable(entry.value),
    'Savings & SIP': List<String>.unmodifiable(_rules.savingsKeywords),
    'Transfer / Ignore': List<String>.unmodifiable(_rules.transferKeywords),
  });

  static List<String> get modelRuleCategories => categories.where((category) =>
      !const {'Other', 'Transfer / Ignore', 'Savings & SIP'}.contains(category)).toList();

  static String normalizeModelKeyword(String keyword) =>
      CategoryRule.normalizeModelKeyword(keyword);

  static bool modelRuleMatches(String merchant, String keyword) =>
      CategoryRule.isCanonicalModelKeyword(keyword) &&
      _matchesPhrase(CategoryRule.normalizeMerchantText(merchant), keyword);

  static bool _matchesPhrase(String merchant, String keyword) =>
      ' $merchant '.contains(' $keyword ');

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

  static CategorisationResult categorize(
    String merchantOrText,
    Map<String, String> learnedRules, {
    Map<String, String> modelGeneratedRules = const {},
  }) {
    final lower = merchantOrText.toLowerCase();
    final txType = classifyType(merchantOrText);
    late final normalizedMerchant = CategoryRule.normalizeMerchantText(merchantOrText);

    if (txType == TransactionType.transfer) {
      return const CategorisationResult(type: TransactionType.transfer, category: 'Transfer / Ignore', needsReview: false);
    }
    if (txType == TransactionType.savings) {
      return const CategorisationResult(type: TransactionType.savings, category: 'Savings & SIP', needsReview: false);
    }

    for (final entry in learnedRules.entries) {
      if (entry.key.isNotEmpty && _matchesKeyword(lower, entry.key)) {
        return CategorisationResult(type: txType, category: entry.value, needsReview: false);
      }
    }
    for (final entry in learnedRules.entries) {
      if (CategoryRule.isCanonicalModelKeyword(entry.key) &&
          _matchesPhrase(normalizedMerchant, entry.key)) {
        return CategorisationResult(type: txType, category: entry.value, needsReview: false);
      }
    }

    CategorisationResult? marketplaceFallback;
    for (final entry in _rules.categoryKeywords.entries) {
      final keyword = entry.value
          .where((keyword) => _matchesKeyword(lower, keyword))
          .firstOrNull;
      if (keyword == null) continue;

      final prebuilt = CategorisationResult(
        type: txType,
        category: entry.key,
        needsReview: _rules.genericMarketplaces.any(
          (marketplace) => _matchesKeyword(lower, marketplace),
        ),
      );
      if (!_rules.genericMarketplaces.contains(keyword)) return prebuilt;
      marketplaceFallback = prebuilt;
      break;
    }

    if (modelGeneratedRules.isNotEmpty) {
      final eligibleCategories = modelRuleCategories.toSet();
      MapEntry<String, String>? bestMatch;
      for (final entry in modelGeneratedRules.entries) {
        final keyword = entry.key;
        if (!eligibleCategories.contains(entry.value) ||
            !CategoryRule.isCanonicalModelKeyword(keyword) ||
            !_matchesPhrase(normalizedMerchant, keyword)) {
          continue;
        }
        final previousKeyword = bestMatch?.key;
        if (previousKeyword == null || keyword.length > previousKeyword.length ||
            (keyword.length == previousKeyword.length && keyword.compareTo(previousKeyword) < 0)) {
          bestMatch = entry;
        }
      }
      if (bestMatch != null) {
        return CategorisationResult(
          type: txType,
          category: bestMatch.value,
          needsReview: true,
        );
      }
    }

    return marketplaceFallback ??
        CategorisationResult(type: txType, category: 'Other', needsReview: true);
  }

  static String extractLocalKeyword(String merchant) {
    final cleaned = merchant.toLowerCase().replaceAll(RegExp(r'[^a-z\s]'), ' ').trim();
    final words = cleaned.split(RegExp(r'\s+')).where(
      (w) => w.length >= 3 && !['paid', 'order', 'bill', 'india', 'pay', 'from', 'the', 'vpa'].contains(w),
    );
    return words.isNotEmpty ? words.first : cleaned;
  }
}
