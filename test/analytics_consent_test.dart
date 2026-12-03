import 'dart:async';
import 'dart:convert';

import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/core/telemetry_config.dart';
import 'package:expense_log_app/models/transaction_item.dart';
import 'package:expense_log_app/modules/analytics/analytics_service.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only aggregate corrections from current consent are sent', () async {
    await HeuristicCategoriser.loadFromAsset();
    final previousFactory = databaseFactoryOrNull;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final preferences = <String, Object?>{};
    final queued = <Map<String, Object?>>[];
    var nextId = 0;
    Completer<void>? pauseQueueRead;
    Completer<void>? queueReadStarted;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? []);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 0}];
          if (sql.contains('FROM app_preferences')) return [preferences];
          if (sql.contains('FROM analytics_queue')) {
            final snapshot = queued.map(Map<String, Object?>.of).toList();
            final pause = pauseQueueRead;
            if (pause != null) {
              pauseQueueRead = null;
              queueReadStarted?.complete();
              await pause.future;
            }
            return snapshot;
          }
          throw StateError('Unexpected query: $sql');
        case 'update':
          if (sql.startsWith('UPDATE ledger_categories')) return 0;
          if (sql.startsWith('DELETE FROM analytics_queue')) {
            final before = queued.length;
            if (!sql.contains('WHERE')) {
              queued.clear();
            } else if (sql.contains('transaction_id')) {
              queued.removeWhere((row) => values.contains(row['transaction_id']));
            } else {
              queued.removeWhere((row) => values.contains(row['id']));
            }
            return before - queued.length;
          }
          if (sql.startsWith('UPDATE app_preferences')) {
            preferences['telemetry_endpoint'] =
                sql.contains('telemetry_endpoint = NULL') ? null : values.single;
            return 1;
          }
          if (sql.startsWith('UPDATE transactions')) return 1;
          throw StateError('Unexpected update: $sql');
        case 'insert':
          if (sql.contains('INTO app_preferences')) {
            preferences.addAll({
              'id': values[0],
              'setup_completed': values[1],
              'setup_step': 'welcome',
              'telemetry_endpoint': null,
            });
            return 1;
          }
          if (sql.contains('INTO targets')) return 1;
          if (sql.contains('INTO ledger_categories')) return 1;
          if (sql.contains('INTO analytics_queue')) {
            queued.add({
              'id': ++nextId,
              'transaction_id': values[0],
              'predicted_category': values[1],
              'corrected_category': values[2],
            });
            return nextId;
          }
          throw StateError('Unexpected insert: $sql');
        case 'execute':
          return null;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(databaseChannel, null);
    });

    final db = AppDatabase.instance;
    final fresh = await db.getAppPreferences();
    expect(fresh.setupCompleted, isFalse);
    expect(fresh.telemetryEnabled, isFalse);

    Future<void> correct(int id) {
      final original = TransactionItem(
        id: id,
        amount: 41.50,
        type: TransactionType.expense,
        merchant: 'Sample private merchant',
        source: 'manual',
        timestamp: DateTime(2026, 1, 1),
        autoCategory: 'Sample private category',
        finalCategory: 'Sample private category',
      );
      return db.updateTransaction(
        original: original,
        edited: original.copyWith(finalCategory: 'Health', isCorrected: true),
      );
    }

    final sent = <http.Request>[];
    Completer<void>? requestStarted;
    Completer<void>? requestRelease;
    await http.runWithClient(() async {
      await correct(42);
      await AnalyticsService.syncPending();
      expect(queued, isEmpty);
      expect(sent, isEmpty);

      final endpoint = TelemetryConfig.endpoint;
      if (endpoint == null) {
        await expectLater(db.setTelemetryEnabled(true), throwsStateError);
        expect((await db.getAppPreferences()).telemetryEnabled, isFalse);
        return;
      }

      preferences['telemetry_endpoint'] = 'https://previous-receiver.example/events';
      queued.add({'id': 3, 'transaction_id': 38, 'predicted_category': 'Other', 'corrected_category': 'Food'});
      expect((await db.getAppPreferences()).telemetryEnabled, isFalse);
      await AnalyticsService.syncPending();
      expect(sent, isEmpty);

      await db.setTelemetryEnabled(true);
      expect(queued, isEmpty, reason: 'the old receiver queue does not carry over');
      await correct(43);
      await correct(44);
      await AnalyticsService.syncPending();

      final request = sent.single;
      expect(request.url, endpoint);
      expect(request.followRedirects, isFalse);
      expect(jsonDecode(request.body), {
        'app': 'expense_log_v1',
        'category_corrections': [
          {'predicted_category': 'Other', 'corrected_category': 'Health', 'count': 2},
        ],
      });
      expect(queued, isEmpty);

      await correct(45);
      final release = Completer<void>();
      final started = Completer<void>();
      pauseQueueRead = release;
      queueReadStarted = started;
      final cancelledSync = AnalyticsService.syncPending();
      await started.future;
      var drained = false;
      final drain = AnalyticsService.cancelAndDrainPendingSync().then((_) => drained = true);
      await Future<void>.delayed(Duration.zero);
      expect(drained, isFalse);
      release.complete();
      await drain;
      await cancelledSync;
      expect(sent, hasLength(1), reason: 'a captured batch must not send after opt-out');

      requestStarted = Completer<void>();
      requestRelease = Completer<void>();
      final sending = AnalyticsService.syncPending();
      await requestStarted!.future;
      var requestDrained = false;
      final sendDrain = AnalyticsService.cancelAndDrainPendingSync().then((_) => requestDrained = true);
      await Future<void>.delayed(Duration.zero);
      expect(requestDrained, isFalse);
      requestRelease!.complete();
      await sendDrain;
      await sending;
      expect(queued, isNotEmpty, reason: 'cancelled in-flight response must not delete the queue');

      await db.setTelemetryEnabled(false);
      expect(queued, isEmpty);
      await correct(46);
      await AnalyticsService.syncPending();
      expect(queued, isEmpty);
      expect(sent, hasLength(2));

      await db.setTelemetryEnabled(true);
      await AnalyticsService.syncPending();
      expect(sent, hasLength(2), reason: 'opting in again cannot send a discarded batch');
    }, () => MockClient((request) async {
      sent.add(request);
      final gate = requestRelease;
      if (gate != null) {
        requestStarted!.complete();
        await gate.future;
        requestRelease = null;
      }
      return http.Response('', 204);
    }));
  });
}
