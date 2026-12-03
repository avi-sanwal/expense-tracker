import 'dart:async';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _tap(WidgetTester tester, String label) async {
  final action = find.text(label);
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action.hitTestable());
  await tester.pumpAndSettle();
}

Widget _setup({
  String? recipient = 'telemetry.example.com',
  OfflineModelService? offlineModel,
  SetupStep initialStep = SetupStep.welcome,
  SetupProgress? onProgress,
  required SetupCompletion onFinish,
}) =>
    MaterialApp(
      home: SetupScreen(
        monthlyLimit: 25000,
        yearlyLimit: 300000,
        telemetryRecipient: recipient,
        offlineModel: offlineModel,
        initialStep: initialStep,
        onProgress: onProgress ?? ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
        onFinish: onFinish,
      ),
    );

Future<void> _reachTargets(WidgetTester tester) async {
  await _tap(tester, 'Continue');
  await _tap(tester, 'Continue');
  await _tap(tester, 'Skip assistance');
  await _tap(tester, 'Skip accounts');
  await _tap(tester, 'Skip statement');
}

void main() {
  const notificationChannel = MethodChannel('com.expenselog/notifications_control');

  testWidgets('optional access and confirmed targets resume after remount', (tester) async {
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'hasNotificationAccess') return false;
      if (call.method == 'getSelectedNotificationAppLabels') return <String>[];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));
    var savedStep = SetupStep.welcome;
    double monthly = 25000;
    double yearly = 300000;
    Future<void> progress({required SetupStep step, double? monthlyLimit, double? yearlyLimit,
      AssistanceChoice? assistanceChoice, required bool saveAssistanceChoice}) async {
      savedStep = step;
      monthly = monthlyLimit ?? monthly;
      yearly = yearlyLimit ?? yearly;
    }
    Future<void> finish({required double monthlyLimit, required double yearlyLimit,
      required bool telemetryEnabled}) async {}
    await tester.pumpWidget(_setup(onFinish: finish, onProgress: progress));
    expect(find.text('Welcome to Expense Log'), findsOneWidget);
    expect(calls, isEmpty);
    await _reachTargets(tester);
    expect(calls, isNot(contains('openNotificationSettings')));
    expect(calls, isNot(contains('getNotificationApps')));
    expect(find.text('Set spending targets'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Monthly limit (\u20b9)'), '22500');
    await _tap(tester, 'Continue');
    expect(monthly, 22500);
    expect(yearly, 300000);
    expect(savedStep, SetupStep.options);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: monthly, yearlyLimit: yearly, telemetryRecipient: 'telemetry.example.com',
      initialStep: savedStep, onProgress: progress, onFinish: finish,
    )));
    expect(find.text('Choose optional features'), findsOneWidget);
    await _tap(tester, 'Back');
    expect(tester.widget<TextFormField>(
      find.widgetWithText(TextFormField, 'Monthly limit (\u20b9)'),
    ).controller!.text, '22500');
    expect(calls, isNot(contains('openNotificationSettings')));
  });

  testWidgets('failed progress stays on the current step and global skip finishes', (tester) async {
    var attempts = 0;
    var finished = false;
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'hasNotificationAccess') return false;
      if (call.method == 'getSelectedNotificationAppLabels') return <String>[];
      throw StateError('Unexpected call ${call.method}');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));
    await tester.pumpWidget(_setup(onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {
      if (attempts++ == 0) throw StateError('Setup is no longer in progress.');
    }, onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {
      finished = true;
      expect(telemetryEnabled, isFalse);
    }));
    await _tap(tester, 'Continue');
    expect(find.text('Welcome to Expense Log'), findsOneWidget);
    expect(find.text('Could not save setup. Please try again.'), findsOneWidget);
    await _tap(tester, 'Continue');
    await _tap(tester, 'Skip setup');
    expect(finished, isTrue);
    expect(calls, isNot(contains('getNotificationApps')));
  });

  testWidgets('setup defaults keep offline AI and telemetry off', (tester) async {
    final offlineModel = _SetupOfflineModel();
    addTearDown(offlineModel.dispose);
    final platformCalls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      platformCalls.add(call.method);
      if (call.method == 'hasNotificationAccess') return false;
      if (call.method == 'getSelectedNotificationAppLabels') return <String>[];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));

    ({double monthly, double yearly, bool telemetry})? saved;
    await tester.pumpWidget(_setup(offlineModel: offlineModel, onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {
      saved = (monthly: monthlyLimit, yearly: yearlyLimit, telemetry: telemetryEnabled);
    }));

    await _reachTargets(tester);
    await _tap(tester, 'Continue');
    expect(find.textContaining('telemetry.example.com'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Share category corrections'),
    ).value, isFalse);
    await _tap(tester, 'Finish setup');

    expect(saved, (monthly: 25000.0, yearly: 300000.0, telemetry: false));
    expect(platformCalls, isNot(contains('openNotificationSettings')));
    expect(offlineModel.enableCalls, 0);
  });

  testWidgets('explicit opt-in starts the model download without blocking setup', (tester) async {
    final offlineModel = _SetupOfflineModel();
    addTearDown(offlineModel.dispose);
    var finished = false;
    await tester.pumpWidget(_setup(offlineModel: offlineModel, onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {
      finished = true;
    }));

    await _tap(tester, 'Continue');
    await _tap(tester, 'Continue');
    await _tap(tester, 'On-device Qwen');
    await _tap(tester, 'Offline AI');
    expect(offlineModel.enableCalls, 1);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.25);
    await _tap(tester, 'Continue');
    await _tap(tester, 'Continue');
    await _tap(tester, 'Continue');
    await _tap(tester, 'Continue');
    await _tap(tester, 'Finish setup');

    expect(finished, isTrue);
    expect(offlineModel.downloading, isTrue);
    offlineModel.download.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('setup validates budget inputs and can retry a failed save', (tester) async {
    var attempts = 0;
    double? savedMonthly;
    await tester.pumpWidget(_setup(onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {
      if (attempts++ == 0) throw StateError('Simulated storage failure');
      savedMonthly = monthlyLimit;
    }));

    await _reachTargets(tester);
    final monthly = find.widgetWithText(TextFormField, 'Monthly limit (\u20b9)');
    await tester.enterText(monthly, 'Infinity');
    await _tap(tester, 'Continue');
    expect(find.text('Enter a valid limit greater than zero.'), findsOneWidget);
    expect(attempts, 0);

    await tester.enterText(monthly, '22500.50');
    await _tap(tester, 'Continue');
    await _tap(tester, 'Finish setup');
    expect(find.text('Could not save setup. Please try again.'), findsOneWidget);
    await _tap(tester, 'Finish setup');
    expect(savedMonthly, 22500.50);
  });

  testWidgets('telemetry opt-in requires a configured recipient and an explicit choice', (tester) async {
    bool? enabled;
    Future<void> save({
      required double monthlyLimit,
      required double yearlyLimit,
      required bool telemetryEnabled,
    }) async {
      enabled = telemetryEnabled;
    }

    await tester.pumpWidget(_setup(recipient: null, onFinish: save));
    await _reachTargets(tester);
    await _tap(tester, 'Continue');
    expect(find.text('Share category corrections'), findsNothing);
    await _tap(tester, 'Finish setup');
    expect(enabled, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_setup(onFinish: save));
    await _reachTargets(tester);
    await _tap(tester, 'Continue');
    await _tap(tester, 'Share category corrections');
    await _tap(tester, 'Finish setup');
    expect(enabled, isTrue);
  });

  testWidgets('notification status refreshes after grant and revocation', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var granted = false;
    var opened = 0;
    var enumerations = 0;
    final selected = <String>{'sample.bank'};
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      switch (call.method) {
        case 'hasNotificationAccess': return granted;
        case 'getSelectedNotificationAppLabels': return [
          if (selected.contains('sample.bank')) 'Bank',
          if (selected.contains('sample.chat')) 'Chat',
        ];
        case 'getNotificationApps':
          enumerations++;
          return [
          {'packageName': 'sample.bank', 'label': 'Bank', 'selected': selected.contains('sample.bank')},
          {'packageName': 'sample.chat', 'label': 'Chat', 'selected': selected.contains('sample.chat')},
        ];
        case 'setNotificationApps':
          selected..clear()..addAll(List<String>.from(call.arguments as List));
          return null;
        case 'openNotificationSettings': opened++; return null;
        default: throw StateError('Unexpected call ${call.method}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));
    await tester.pumpWidget(_setup(onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {}));
    await _tap(tester, 'Continue');
    expect(find.text('Notification access: Not granted'), findsOneWidget);
    expect(find.text('Selected apps: Bank'), findsOneWidget);
    expect(enumerations, 0);
    expect(find.text('Notifications can be processed after setup if access is granted and apps are selected.'), findsOneWidget);
    await _tap(tester, 'Select notification apps');
    expect(enumerations, 1);
    await _tap(tester, 'Chat');
    await _tap(tester, 'Save');
    expect(find.text('Selected apps: Bank, Chat'), findsOneWidget);
    await _tap(tester, 'Open Android settings');
    expect(opened, 1);
    granted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Notification access: Granted'), findsOneWidget);
    granted = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Notification access: Not granted'), findsOneWidget);
    await _tap(tester, 'Continue');
    expect(find.text('Choose assistance'), findsOneWidget);
    await _tap(tester, 'Skip assistance');
    expect(find.text('Set up accounts'), findsOneWidget);
    await _tap(tester, 'Skip accounts');
    await _tap(tester, 'Skip statement');
    expect(find.text('Set spending targets'), findsOneWidget);
    expect(enumerations, 1);
  });

  testWidgets('notification setup asks for access and selected apps only when requested', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var platformSettingsOpened = false;
    var enumerations = 0;
    List<String>? savedApps;
    messenger.setMockMethodCallHandler(notificationChannel, (call) async {
      switch (call.method) {
        case 'hasNotificationAccess':
          return false;
        case 'getSelectedNotificationAppLabels':
          return savedApps?.map((id) => id == 'sample.bank' ? 'Bank' : 'Chat').toList() ?? <String>[];
        case 'openNotificationSettings':
          platformSettingsOpened = true;
          return null;
        case 'getNotificationApps':
          enumerations++;
          return [
            {'packageName': 'sample.bank', 'label': 'Bank', 'selected': false},
            {'packageName': 'sample.chat', 'label': 'Chat', 'selected': false},
          ];
        case 'setNotificationApps':
          savedApps = List<String>.from(call.arguments as List);
          return null;
        default:
          throw StateError('Unexpected call ${call.method}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(notificationChannel, null));

    await tester.pumpWidget(_setup(onFinish: ({
      required monthlyLimit, required yearlyLimit, required telemetryEnabled,
    }) async {}));
    await _tap(tester, 'Continue');
    expect(platformSettingsOpened, isFalse);
    expect(enumerations, 0);
    await _tap(tester, 'Select notification apps');
    expect(enumerations, 1);
    await _tap(tester, 'Bank');
    await _tap(tester, 'Save');
    expect(savedApps, ['sample.bank']);
    expect(platformSettingsOpened, isFalse);
    await _tap(tester, 'Open Android settings');
    expect(platformSettingsOpened, isTrue);
  });
}

class _SetupOfflineModel extends OfflineModelService {
  final download = Completer<void>();
  int enableCalls = 0;

  @override
  bool get enabled => enableCalls > 0;

  @override
  bool get ready => enabled && download.isCompleted;

  @override
  bool get downloading => enabled && !download.isCompleted;

  @override
  double? get progress => downloading ? 0.25 : null;

  @override
  Future<void> enable() async {
    enableCalls++;
    notifyListeners();
    await download.future;
    notifyListeners();
  }
}
