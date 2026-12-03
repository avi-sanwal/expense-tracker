import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../core/telemetry_config.dart';
import '../categorisation/heuristic_categoriser.dart';

class AnalyticsService {
  static const _batchSize = 100;
  static Future<void>? _syncing;
  static bool _syncRequested = false;
  static int _generation = 0;
  static http.Client? _activeClient;

  static void cancelPendingSync() {
    _generation++;
    _syncRequested = false;
    final client = _activeClient;
    _activeClient = null;
    client?.close();
  }

  /// Cancels the current sync and waits for its pending work to finish.
  /// Callers must prevent new sync requests until their operation completes.
  static Future<void> cancelAndDrainPendingSync() async {
    cancelPendingSync();
    final pending = _syncing;
    if (pending != null) await pending;
  }

  static Future<void> syncPending() {
    final endpoint = TelemetryConfig.endpoint;
    if (endpoint == null) return Future.value();

    _syncRequested = true;
    return _syncing ??= _sendPending(endpoint);
  }

  static Future<void> _sendPending(Uri endpoint) async {
    try {
      do {
        _syncRequested = false;
        final generation = _generation;
        final more = await _sendBatch(endpoint, generation);
        _syncRequested = _syncRequested || (more && generation == _generation);
      } while (_syncRequested);
    } on DatabaseException {
      AppLogger.error('AnalyticsService', 'Could not read or update the telemetry queue');
    } finally {
      _syncing = null;
    }
  }

  static Future<bool> _sendBatch(Uri endpoint, int generation) async {
    final db = AppDatabase.instance;
    if (!(await db.getAppPreferences()).telemetryEnabled || generation != _generation) return false;
    final events = await db.getQueuedAnalytics(limit: _batchSize);
    if (events.isEmpty || generation != _generation ||
        !(await db.getAppPreferences()).telemetryEnabled || generation != _generation) {
      return false;
    }

    final counts = <({String predicted, String corrected}), int>{};
    for (final event in events) {
      final categories = (
        predicted: HeuristicCategoriser.categoryForSharing(event.predictedCategory),
        corrected: HeuristicCategoriser.categoryForSharing(event.correctedCategory),
      );
      counts.update(categories, (count) => count + 1, ifAbsent: () => 1);
    }

    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'app': 'expense_log_v1',
        'category_corrections': [
          for (final entry in counts.entries)
            {
              'predicted_category': entry.key.predicted,
              'corrected_category': entry.key.corrected,
              'count': entry.value,
            },
        ],
      });
    final client = http.Client();
    _activeClient = client;
    try {
      final response = await client.send(request).timeout(const Duration(seconds: 15));
      if (generation != _generation) return false;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        AppLogger.error('AnalyticsService', 'Telemetry sync failed', error: 'HTTP ${response.statusCode}');
        _syncRequested = false;
        return false;
      }
      await db.clearAnalyticsQueue(events.map((event) => event.id).toList());
      return events.length == _batchSize;
    } on http.ClientException {
      if (generation == _generation) {
        AppLogger.error('AnalyticsService', 'Telemetry sync failed', error: 'Network error');
      }
      return false;
    } on TimeoutException {
      if (generation == _generation) {
        AppLogger.error('AnalyticsService', 'Telemetry sync failed', error: 'Request timed out');
      }
      return false;
    } finally {
      if (identical(_activeClient, client)) {
        _activeClient = null;
        client.close();
      }
    }
  }
}
