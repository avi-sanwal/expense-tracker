import 'dart:convert';
import 'dart:typed_data';

import '../core/calendar_date.dart';
import 'category_rule.dart';
import 'transaction_item.dart';

class LocalBackup {
  static const _legacyVersion = 1;
  static const _version = 2;
  static const _maxBytes = 32 * 1024 * 1024;
  static final _timestampShape = RegExp(
    r'^[+-]?\d{4,6}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d'
    r'(?:\.\d{1,6})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)?$',
  );

  const LocalBackup._({
    required this.exportedAt,
    required this.monthlyLimit,
    required this.yearlyLimit,
    required this.learnedRules,
    required this.modelGeneratedRules,
    required this.transactions,
  });

  final DateTime exportedAt;
  final double monthlyLimit;
  final double yearlyLimit;
  final Map<String, String> learnedRules;
  final Map<String, String> modelGeneratedRules;
  final List<TransactionItem> transactions;

  static Future<LocalBackup> read(Stream<List<int>> chunks) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      _checkSize(buffer.length + chunk.length);
      buffer.add(chunk);
    }
    final root = _object(jsonDecode(utf8.decode(buffer.takeBytes())));
    final version = root['version'];
    if (root.containsKey('version') && version != _legacyVersion && version != _version) {
      throw const FormatException('Unsupported backup version.');
    }

    final targets = _object(root['targets']);
    final rawRules = _object(root['learned_rules']);
    final rules = {
      for (final entry in rawRules.entries)
        _text(entry.key): _text(entry.value),
    };
    final rawModelRules = version == _version
        ? _object(root['model_generated_rules'])
        : <String, dynamic>{};
    final userKeywords = rules.keys.map((key) => key.toLowerCase()).toSet();
    final modelRules = <String, String>{};
    for (final entry in rawModelRules.entries) {
      final keyword = CategoryRule.normalizeModelKeyword(entry.key);
      if (userKeywords.contains(keyword) || modelRules.containsKey(keyword)) {
        throw const FormatException('Category rule keywords must be unique.');
      }
      modelRules[keyword] = _text(entry.value);
    }
    final rawTransactions = root['transactions'];
    if (rawTransactions is! List) throw const FormatException('Missing transactions.');
    final ids = <int>{};
    final transactions = <TransactionItem>[];
    for (final rawItem in rawTransactions) {
      final item = _object(rawItem);
      final id = item['id'];
      if (id is! int || id <= 0 || id == 0x7fffffffffffffff || !ids.add(id)) {
        throw const FormatException('Invalid transaction identifier.');
      }
      final type = item['type'];
      if (!TransactionType.values.any((value) => value.name == type)) {
        throw const FormatException('Unknown transaction type.');
      }
      _positiveNumber(item['amount']);
      if (item['merchant'] is! String) {
        throw const FormatException('Invalid transaction merchant.');
      }
      _text(item['source']);
      _date(item['timestamp']);
      _text(item['auto_category']);
      _text(item['final_category']);
      _flag(item['is_corrected']);
      _flag(item['needs_review']);
      final possibleDuplicate = item.containsKey('possible_duplicate')
          ? item['possible_duplicate']
          : 0;
      _flag(possibleDuplicate);
      transactions.add(TransactionItem.fromMap({
        ...item,
        'possible_duplicate': possibleDuplicate,
      }));
    }

    return LocalBackup._(
      exportedAt: _date(root['exported_at']),
      monthlyLimit: _positiveNumber(targets['monthly']),
      yearlyLimit: _positiveNumber(targets['yearly']),
      learnedRules: Map.unmodifiable(rules),
      modelGeneratedRules: Map.unmodifiable(modelRules),
      transactions: List.unmodifiable(transactions),
    );
  }

  static String encode({
    required DateTime exportedAt,
    required Map<String, double> targets,
    required Map<String, String> learnedRules,
    Map<String, String> modelGeneratedRules = const {},
    required List<TransactionItem> transactions,
  }) {
    return const JsonEncoder.withIndent('  ').convert({
      'version': modelGeneratedRules.isEmpty ? _legacyVersion : _version,
      'exported_at': exportedAt.toIso8601String(),
      'targets': targets,
      'learned_rules': learnedRules,
      if (modelGeneratedRules.isNotEmpty) 'model_generated_rules': modelGeneratedRules,
      'transactions': transactions.map((item) => item.toMap()).toList(),
    });
  }

  static Uint8List fileBytes(String json) {
    final bytes = utf8.encode(json);
    _checkSize(bytes.length);
    return bytes;
  }

  static void _checkSize(int bytes) {
    if (bytes > _maxBytes) {
      throw const FormatException('Backup file exceeds the 32 MB limit.');
    }
  }

  static Map<String, dynamic> _object(Object? value) {
    if (value is Map<String, dynamic>) return value;
    throw const FormatException('Expected an object.');
  }

  static String _text(Object? value) {
    if (value is String && value.trim().isNotEmpty) return value;
    throw const FormatException('Expected a non-empty string.');
  }

  static DateTime _date(Object? value) {
    final text = _text(value);
    final date = DateTime.tryParse(text);
    if (date != null && _timestampShape.hasMatch(text) &&
        hasValidIsoCalendarDate(text)) {
      return date;
    }
    throw const FormatException('Invalid date.');
  }

  static double _positiveNumber(Object? value) {
    if (value is num && value.isFinite && value > 0) return value.toDouble();
    throw const FormatException('Expected a positive, finite number.');
  }

  static void _flag(Object? value) {
    if (value is! int || (value != 0 && value != 1)) {
      throw const FormatException('Invalid transaction state.');
    }
  }
}
