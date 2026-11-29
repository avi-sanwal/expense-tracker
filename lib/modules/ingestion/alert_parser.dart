import 'dart:async';
import 'package:flutter/services.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/transaction_item.dart';
import '../categorisation/heuristic_categoriser.dart';

class ParsedAlert {
  final double amount;
  final String merchant;
  final DateTime timestamp;
  final bool isOrderDetailAlert;

  const ParsedAlert({
    required this.amount,
    required this.merchant,
    required this.timestamp,
    this.isOrderDetailAlert = false,
  });
}

class NotificationSource {
  final String packageName;
  final String label;
  final bool selected;

  const NotificationSource({required this.packageName, required this.label, required this.selected});
}

class AlertParser {
  static const MethodChannel _controlChannel = MethodChannel('com.expenselog/notifications_control');
  static const EventChannel _eventChannel = EventChannel('com.expenselog/notifications_stream');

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

    final amtMatch = RegExp(r'(?:rs\.?|inr|₹)\s*([0-9,]+(?:\.[0-9]{1,2})?)', caseSensitive: false).firstMatch(text);
    if (amtMatch == null) {
      AppLogger.warn('AlertParser', 'Could not parse alert', reason: 'No Rs./INR/₹ amount found');
      return null;
    }

    final amount = double.tryParse(amtMatch.group(1)!.replaceAll(',', ''));
    if (amount == null || amount <= 0) {
      AppLogger.warn('AlertParser', 'Could not parse alert', reason: 'Invalid or non-positive amount');
      return null;
    }

    final isOrderAlert = text.toLowerCase().contains('ordered:') || text.toLowerCase().contains('order confirmed');

    final merchMatch = RegExp(
      r'(?:\bat\b|\btowards\b|\bto\b|\bfrom\b|\bpaid on\b|\bordered:\b)\s+([A-Za-z0-9\s&._-]{2,40}?)(?:\s+on\b|\s+via\b|\s+ref\b|[.,]|$)',
      caseSensitive: false,
    ).firstMatch(text);
    final merchant = merchMatch != null ? merchMatch.group(1)!.trim() : 'Notification Entry';

    return ParsedAlert(
      amount: amount,
      merchant: merchant,
      timestamp: DateTime.now(),
      isOrderDetailAlert: isOrderAlert,
    );
  }

  static Future<String> processAndSave(String rawText, {String source = 'notification'}) async {
    try {
      final parsed = parseText(rawText);
      if (parsed == null) return 'Ignored (not a valid transaction alert — see Logs for reason)';

      final db = AppDatabase.instance;
      final rules = await db.getLearnedRules();

      if (parsed.isOrderDetailAlert) {
        final pendingWallet = await db.findGenericWalletSpend(parsed.amount, parsed.timestamp);
        if (pendingWallet != null && pendingWallet.id != null) {
          final enriched = HeuristicCategoriser.categorize(parsed.merchant, rules);
          await db.enrichTransaction(pendingWallet.id!, parsed.merchant, enriched.category);
          AppLogger.info('AlertParser', 'Enriched wallet spend #${pendingWallet.id} with "${parsed.merchant}"');
          return 'Enriched wallet spend with "${parsed.merchant}" → ${enriched.category}';
        }
      }

      if (await db.isDuplicateWithinMinutes(parsed.amount, parsed.timestamp)) {
        AppLogger.info('AlertParser', 'Skipped duplicate alert (₹${parsed.amount} within ±5 min)');
        return 'Skipped duplicate alert (same amount within 5 minutes)';
      }

      final result = HeuristicCategoriser.categorize(parsed.merchant, rules);
      await db.insertTransaction(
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
      AppLogger.info('AlertParser', 'Logged ₹${parsed.amount.toStringAsFixed(0)} at ${parsed.merchant}');
      return 'Logged ₹${parsed.amount.toStringAsFixed(0)} at ${parsed.merchant} (${result.category})';
    } catch (e, st) {
      AppLogger.error('AlertParser', 'Failed to process alert', error: e, stackTrace: st);
      return 'Error processing alert: $e';
    }
  }
}
