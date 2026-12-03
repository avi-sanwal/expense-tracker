import 'dart:async';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/inr_paise_parser.dart';
import '../../models/ledger_entry.dart';
import '../../models/transaction_item.dart';
import '../categorisation/heuristic_categoriser.dart';

enum AlertMovementDirection { debit, credit }

final class ParsedAlertEvidence {
  const ParsedAlertEvidence({
    this.exactInrAmount,
    this.direction,
  });

  final MinorUnitMoney? exactInrAmount;
  final AlertMovementDirection? direction;
}

class ParsedAlert {
  final double amount;
  final String merchant;
  final DateTime timestamp;
  final ParsedAlertEvidence? evidence;

  const ParsedAlert({
    required this.amount,
    required this.merchant,
    required this.timestamp,
    this.evidence,
  });
}

class NotificationSource {
  final String packageName;
  final String label;
  final bool selected;

  const NotificationSource({required this.packageName, required this.label, required this.selected});
}

class AlertSaveResult {
  const AlertSaveResult({required this.category, required this.possibleDuplicate});

  final String category;
  final bool possibleDuplicate;

  String get message => possibleDuplicate
      ? 'Alert saved. Review the possible duplicate on the dashboard.'
      : 'Alert saved.';
}

class AlertParser {
  static const MethodChannel _controlChannel = MethodChannel('com.expenselog/notifications_control');
  static const EventChannel _eventChannel = EventChannel('com.expenselog/notifications_stream');
  static final RegExp _amountPattern = RegExp(
    r'(?:rs\.?|inr|₹)\s*([0-9,]+(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );
  static final RegExp _validGroupedInteger = RegExp(
    r'^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,2}(?:,[0-9]{2})*,[0-9]{3})$',
  );
  static final RegExp _amountTokenContinuation = RegExp(r'[0-9A-Za-z,.]');
  static final RegExp _debitDirection = RegExp(r'\bdebited\b', caseSensitive: false);
  static final RegExp _creditDirection = RegExp(r'\bcredited\b', caseSensitive: false);
  static final RegExp _debitAfterAmount = RegExp(
    r'^\s*(?:(?:has\s+been|was|is)\s+)?debited\b',
    caseSensitive: false,
  );
  static final RegExp _creditAfterAmount = RegExp(
    r'^\s*(?:(?:has\s+been|was|is)\s+)?credited\b',
    caseSensitive: false,
  );
  static final RegExp _debitBeforeAmount = RegExp(
    r'\b(?:has\s+been|was|is)\s+debited\s+$',
    caseSensitive: false,
  );
  static final RegExp _creditBeforeAmount = RegExp(
    r'\b(?:has\s+been|was|is)\s+credited\s+$',
    caseSensitive: false,
  );

  static Stream<String> get liveNotificationStream =>
      _eventChannel.receiveBroadcastStream().map((event) => event.toString());

  static Future<List<NotificationSource>> getNotificationApps() async {
    final apps = await _controlChannel.invokeListMethod<Map<Object?, Object?>>('getNotificationApps');
    if (apps == null) {
      throw PlatformException(code: 'invalid_response', message: 'Could not load notification apps.');
    }
    return apps.map((app) => NotificationSource(
      packageName: app['packageName'] as String,
      label: app['label'] as String,
      selected: app['selected'] as bool,
    )).toList();
  }

  static Future<void> setNotificationApps(Set<String> packages) =>
      _controlChannel.invokeMethod<void>('setNotificationApps', packages.toList());

  static Future<String?> openNotificationSettings() async {
    try {
      await _controlChannel.invokeMethod('openNotificationSettings');
      AppLogger.info('AlertParser', 'Opened Android Notification Access settings');
      return null;
    } on PlatformException catch (e, st) {
      AppLogger.error('AlertParser', 'Failed to open Notification Access settings', error: e.message ?? e.code, stackTrace: st);
      return 'Could not open settings: ${e.message ?? e.code}';
    } on MissingPluginException catch (e, st) {
      AppLogger.error('AlertParser', 'Native NotificationListenerService bridge not registered', error: e, stackTrace: st);
      return 'Notification bridge not registered on this platform/build.';
    }
  }

  static ParsedAlert? parseText(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) {
      AppLogger.warn('AlertParser', 'Skipped empty alert text');
      return null;
    }
    if (HeuristicCategoriser.isNonTransactionAlert(text)) {
      AppLogger.info('AlertParser', 'Filtered out non-transaction alert (reminder/OTP/disclosure)');
      return null;
    }

    final amountMatches = _amountPattern.allMatches(text).toList();
    final amtMatch = amountMatches.isEmpty ? null : amountMatches.first;
    if (amtMatch == null) {
      AppLogger.warn('AlertParser', 'Could not parse alert', reason: 'No Rs./INR/₹ amount found');
      return null;
    }

    final amount = double.tryParse(amtMatch.group(1)!.replaceAll(',', ''));
    if (amount == null || !amount.isFinite || amount <= 0) {
      AppLogger.warn('AlertParser', 'Could not parse alert', reason: 'Invalid or non-positive amount');
      return null;
    }

    final hasSingleAmount = amountMatches.length == 1;
    final exactInrAmount = hasSingleAmount ? _exactInrAmount(text, amtMatch) : null;
    final direction = exactInrAmount == null
        ? null
        : _movementDirection(text, amtMatch);
    final evidence = exactInrAmount == null && direction == null
        ? null
        : ParsedAlertEvidence(
            exactInrAmount: exactInrAmount,
            direction: direction,
          );

    final merchMatch = RegExp(
      r'(?:\bat\b|\btowards\b|\bto\b|\bfrom\b|\bpaid on\b|\bordered:\b)\s+([A-Za-z0-9\s&._-]{2,40}?)(?:\s+on\b|\s+via\b|\s+ref\b|[.,]|$)',
      caseSensitive: false,
    ).firstMatch(text);
    final merchant = merchMatch?.group(1)?.trim() ?? '';

    return ParsedAlert(
      amount: amount,
      merchant: merchant.isEmpty ? 'Notification Entry' : merchant,
      timestamp: DateTime.now(),
      evidence: evidence,
    );
  }

  static MinorUnitMoney? _exactInrAmount(String text, RegExpMatch amountMatch) {
    final amountText = amountMatch.group(1)!;
    final integerText = amountText.split('.').first;
    if (!_validGroupedInteger.hasMatch(integerText)) return null;
    if (amountMatch.end < text.length &&
        _amountTokenContinuation.hasMatch(text[amountMatch.end])) {
      return null;
    }

    final amountPaise = parseRupeesToPaise(amountText.replaceAll(',', ''));
    if (amountPaise == null) return null;
    return MinorUnitMoney(
      minorUnits: amountPaise,
      currencyCode: 'INR',
      currencyPrecision: 2,
    );
  }

  static AlertMovementDirection? _movementDirection(
    String text,
    RegExpMatch amountMatch,
  ) {
    final hasDebit = _debitDirection.hasMatch(text);
    final hasCredit = _creditDirection.hasMatch(text);
    if (hasDebit == hasCredit) return null;

    final beforeAmount = text.substring(0, amountMatch.start);
    final afterAmount = text.substring(amountMatch.end);
    final debitIsTiedToAmount =
        _debitBeforeAmount.hasMatch(beforeAmount) ||
        _debitAfterAmount.hasMatch(afterAmount);
    final creditIsTiedToAmount =
        _creditBeforeAmount.hasMatch(beforeAmount) ||
        _creditAfterAmount.hasMatch(afterAmount);
    if (debitIsTiedToAmount == creditIsTiedToAmount) return null;
    return debitIsTiedToAmount
        ? AlertMovementDirection.debit
        : AlertMovementDirection.credit;
  }

  static Future<String> processAndSave(String rawText, {String source = 'notification'}) async {
    final parsed = parseText(rawText);
    if (parsed == null) return 'Ignored (invalid transaction alert).';
    try {
      final result = await saveParsedAlert(parsed, source: source);
      final reviewNote = result.possibleDuplicate ? ' - possible duplicate. Please review.' : '';
      return 'Logged ₹${parsed.amount.toStringAsFixed(0)} at ${parsed.merchant} (${result.category})$reviewNote';
    } on DatabaseException {
      AppLogger.error('AlertParser', 'Could not save transaction alert');
      return 'Could not save transaction alert.';
    }
  }

  static Future<AlertSaveResult> saveParsedAlert(
    ParsedAlert parsed, {
    required String source,
  }) async {
    final db = AppDatabase.instance;
    final rules = await db.getCategoryRules();
    final result = HeuristicCategoriser.categorize(
      parsed.merchant,
      rules.userOwned,
      modelGeneratedRules: rules.modelGenerated,
    );

    final possibleDuplicate = await db.insertAlertWithPossibleDuplicate(
      TransactionItem(
        amount: parsed.amount,
        type: result.type,
        merchant: parsed.merchant,
        source: source,
        timestamp: parsed.timestamp,
        autoCategory: result.category,
        finalCategory: result.category,
        needsReview: result.needsReview,
      ),
    );
    AppLogger.info('AlertParser', 'Saved transaction alert');
    return AlertSaveResult(category: result.category, possibleDuplicate: possibleDuplicate);
  }
}
