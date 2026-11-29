import 'dart:convert';

import 'package:expense_log_app/modules/analytics/analytics_service.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('older unlinked corrections require an explicit sync choice', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final previousFactory = databaseFactoryOrNull;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final queued = <Map<String, Object?>>[
      {'id': 1, 'transaction_id': null, 'keyword_token': 'legacy',
       'predicted_category': 'Food', 'corrected_category': 'Other',
       'timestamp': '2026-01-01T00:00:00'},
      {'id': 2, 'transaction_id': 42, 'keyword_token': 'current',
       'predicted_category': 'Sample private category', 'corrected_category': 'Health',
       'timestamp': '2026-01-02T00:00:00'},
    ];
    final sent = <Map<String, dynamic>>[];
    var verifyServiceDefault = true;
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
          if (sql == 'PRAGMA user_version') return [{'user_version': 2}];
          if (sql.contains('FROM analytics_queue')) return queued;
          return <Map<String, Object?>>[];
        case 'update':
          if (sql.startsWith('DELETE FROM analytics_queue')) {
            final before = queued.length;
            queued.removeWhere((row) => values.contains(row['id']));
            return before - queued.length;
          }
          throw StateError('Unexpected update: $sql');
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

    await http.runWithClient(() async {
      await AnalyticsService.flushCorrections('https://example.com/events');
      expect(sent, hasLength(1));
      final defaultEvents = sent.single['events'] as List<dynamic>;
      expect(defaultEvents, hasLength(1));
      expect(defaultEvents.single['keyword_token'], 'current',
          reason: 'direct service callers must not send legacy entries by default');
      expect(defaultEvents.single['predicted_category'], 'Other');
      expect(defaultEvents.single['corrected_category'], 'Health');
      sent.clear();
      verifyServiceDefault = false;

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            monthlyLimit: 100,
            yearlyLimit: 1200,
            analyticsQueueCount: 2,
            onUpdated: () {},
          ),
        ),
      ));
      final endpoint = find.byWidgetPredicate((widget) =>
          widget is TextField && widget.decoration?.labelText == 'Analytics Endpoint URL');
      await tester.scrollUntilVisible(endpoint, 300, scrollable: find.byType(Scrollable).first);
      await tester.enterText(endpoint, 'https://example.com/events');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      final sync = find.textContaining('Sync Anonymised Analytics');
      await tester.scrollUntilVisible(sync, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(sync);
      await tester.pumpAndSettle();

      expect(sent, isEmpty, reason: 'no request may be sent before the user chooses');
      expect(find.text('Older corrections may be outdated'), findsOneWidget);
      expect(find.textContaining('could not be linked to a transaction'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(queued, hasLength(2));

      await tester.tap(sync);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send current only'));
      await tester.pumpAndSettle();
      expect(sent, hasLength(1));
      final currentEvents = sent.single['events'] as List<dynamic>;
      expect(currentEvents, hasLength(1));
      expect(currentEvents.single['keyword_token'], 'current');
      expect(currentEvents.single, isNot(contains('transaction_id')));
      expect(queued.map((row) => row['id']), [1]);

      await tester.tap(sync);
      await tester.pumpAndSettle();
      queued.add({
        'id': 3, 'transaction_id': null, 'keyword_token': 'new-legacy',
        'predicted_category': 'Food', 'corrected_category': 'Other',
        'timestamp': '2026-01-03T00:00:00',
      });
      await tester.tap(find.text('Send all'));
      await tester.pumpAndSettle();
      expect(sent, hasLength(2));
      final olderEvents = sent.last['events'] as List<dynamic>;
      expect(olderEvents, hasLength(1));
      expect(olderEvents.single['keyword_token'], 'legacy');
      expect(olderEvents.single, isNot(contains('transaction_id')));
      expect(queued.map((row) => row['id']), [3],
          reason: 'a legacy event added after the disclosure was not approved');
      queued.single['id'] = null;
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).clearSnackBars();
      await tester.pumpAndSettle();
      await tester.tap(sync);
      await tester.pumpAndSettle();
      expect(sent, hasLength(2));
      expect(find.text('An older correction cannot be synced because its ID is missing.'), findsOneWidget);
    }, () => MockClient((request) async {
      sent.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response('', verifyServiceDefault ? 503 : 200);
    }));
  });
}
