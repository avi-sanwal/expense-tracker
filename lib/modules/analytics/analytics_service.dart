import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import 'analytics_endpoint.dart';

class AnalyticsService {
  /// Network Call #1: Sends ONLY anonymised category-correction events to your analytics backend.
  static Future<String> flushCorrections(String endpointUrl) async {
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
    final events = await db.getQueuedAnalytics();
    if (events.isEmpty) {
      AppLogger.info('AnalyticsService', 'Flush skipped: queue is empty');
      return 'No queued analytics events to send.';
    }

    if (endpoint.isEmpty) {
      AppLogger.warn('AnalyticsService', 'Flush skipped: no endpoint URL configured');
      return '${events.length} events queued locally (add your analytics endpoint URL in Settings to sync).';
    }

    try {
      final response = await http.post(
        uri!,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'app': 'expense_log_v1',
          'events': events.map((e) => e.toJson()).toList(),
        }),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final ids = events.map((e) => e.id).whereType<int>().toList();
        await db.clearAnalyticsQueue(ids);
        AppLogger.info('AnalyticsService', 'Synced ${events.length} anonymised correction events');
        return 'Synced ${events.length} anonymised correction events.';
      }
      AppLogger.error('AnalyticsService', 'Analytics sync failed',
          error: 'HTTP ${response.statusCode}: ${response.body}');
      return 'Analytics server returned HTTP ${response.statusCode}; events kept in local queue.';
    } catch (e, st) {
      AppLogger.error('AnalyticsService', 'Analytics sync failed with exception', error: e, stackTrace: st);
      return 'Analytics sync failed ($e); ${events.length} events remain safely queued.';
    }
  }
}
