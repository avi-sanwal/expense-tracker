import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../categorisation/heuristic_categoriser.dart';
import 'analytics_endpoint.dart';

class AnalyticsService {
  /// Network Call #1: Sends ONLY anonymised category-correction events to your analytics backend.
  static Future<String> flushCorrections(
    String endpointUrl, {
    Set<int> approvedLegacyIds = const {},
  }) async {
    final endpoint = endpointUrl.trim();
    Uri? uri;
    if (endpoint.isNotEmpty) {
      try {
        uri = AnalyticsEndpoint.parse(endpoint);
      } on FormatException catch (error) {
        AppLogger.warn('AnalyticsService', 'Flush skipped: invalid analytics URL');
        return error.message.toString();
      }
    }

    final db = AppDatabase.instance;
    final queuedEvents = await db.getQueuedAnalytics();
    if (queuedEvents.isEmpty) {
      AppLogger.info('AnalyticsService', 'Flush skipped: queue is empty');
      return 'No queued analytics events to send.';
    }

    if (endpoint.isEmpty) {
      AppLogger.warn('AnalyticsService', 'Flush skipped: no endpoint URL configured');
      return '${queuedEvents.length} events queued locally (add your analytics endpoint URL in Settings to sync).';
    }

    final events = queuedEvents.where((event) =>
        event.transactionId != null || approvedLegacyIds.contains(event.id)).toList();
    if (events.isEmpty) {
      return 'Older corrections remain queued until you choose whether to send them.';
    }

    try {
      final response = await http.post(
        uri!,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'app': 'expense_log_v1',
          'events': [
            for (final event in events)
              {
                ...event.toJson(),
                'predicted_category': HeuristicCategoriser.categoryForSharing(event.predictedCategory),
                'corrected_category': HeuristicCategoriser.categoryForSharing(event.correctedCategory),
              },
          ],
        }),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final ids = events.map((e) => e.id).whereType<int>().toList();
        await db.clearAnalyticsQueue(ids);
        AppLogger.info('AnalyticsService', 'Synced ${events.length} anonymised correction events');
        return 'Synced ${events.length} anonymised correction events.';
      }
      AppLogger.error('AnalyticsService', 'Analytics sync failed',
          error: 'HTTP ${response.statusCode}');
      return 'Analytics server returned HTTP ${response.statusCode}; events kept in local queue.';
    } on http.ClientException {
      AppLogger.error('AnalyticsService', 'Analytics sync failed', error: 'Network error');
      return 'Analytics sync failed due to a network error; ${events.length} events remain safely queued.';
    } on TimeoutException {
      AppLogger.error('AnalyticsService', 'Analytics sync failed', error: 'Request timed out');
      return 'Analytics sync failed because the request timed out; ${events.length} events remain safely queued.';
    }
  }
}
