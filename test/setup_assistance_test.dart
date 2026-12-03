import 'dart:async';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Model extends OfflineModelService {
  bool active = false;
  int enables = 0;
  int disables = 0;
  @override
  bool get enabled => active;
  @override
  Future<void> enable() async { enables++; active = true; notifyListeners(); }
  @override
  Future<void> disable() async { disables++; active = false; notifyListeners(); }
}

class _PendingModel extends _Model {
  final enablingResult = Completer<void>();
  final disableGate = Completer<void>();
  bool pending = false;
  @override
  bool get enabling => pending;
  @override
  Future<void> enable() {
    enables++;
    pending = true;
    return enablingResult.future;
  }
  @override
  Future<void> disable() async {
    disables++;
    await disableGate.future;
    pending = false;
    enablingResult.complete();
  }
}

void main() {
  for (final exit in ['Cloud', 'None', 'Skip assistance', 'Skip setup']) {
    testWidgets('waits for pending Qwen opt-out on $exit', (tester) async {
      final model = _PendingModel();
      addTearDown(model.dispose);
      var advanced = false;
      await tester.pumpWidget(MaterialApp(home: SetupScreen(
        monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
        initialStep: SetupStep.assistance, offlineModel: model,
        onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {
          advanced = true;
        },
        onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {
          advanced = true;
        },
      )));
      await tester.tap(find.text('On-device Qwen'));
      await tester.pump();
      await tester.ensureVisible(find.text('Offline AI'));
      await tester.tap(find.text('Offline AI'));
      await tester.pump();
      expect(model.enabling, isTrue);
      expect(model.enabled, isFalse);
      if (exit == 'Cloud' || exit == 'None') {
        await tester.ensureVisible(find.text(exit));
        await tester.tap(find.text(exit));
        await tester.pump();
        await tester.ensureVisible(find.text('Continue'));
        await tester.tap(find.text('Continue'));
      } else {
        if (exit == 'Skip setup') {
          await tester.ensureVisible(find.text('None'));
          await tester.tap(find.text('None'));
          await tester.pump();
        }
        await tester.ensureVisible(find.text(exit));
        await tester.tap(find.text(exit));
      }
      await tester.pump();
      expect(model.disables, 1);
      expect(advanced, isFalse);
      model.disableGate.complete();
      await tester.pumpAndSettle();
      expect(advanced, isTrue);
    });
  }
  testWidgets('assistance choice is explicit and resumes without downloading', (tester) async {
    final model = _Model();
    addTearDown(model.dispose);
    AssistanceChoice? saved;
    SetupStep step = SetupStep.assistance;
    Future<void> progress({required SetupStep step, double? monthlyLimit,
      double? yearlyLimit, AssistanceChoice? assistanceChoice, bool saveAssistanceChoice = false}) async {
      saved = assistanceChoice;
    }
    Widget screen() => MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: step, initialAssistanceChoice: saved, offlineModel: model,
      onProgress: progress,
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
    ));
    await tester.pumpWidget(screen());
    expect(find.text('On-device Qwen'), findsOneWidget);
    expect(find.text('Cloud'), findsOneWidget);
    expect(find.text('None'), findsOneWidget);
    expect(tester.widget<RadioListTile<AssistanceChoice>>(
      find.widgetWithText(RadioListTile<AssistanceChoice>, 'Cloud'),
    ).groupValue, isNull);
    expect(model.enables, 0);
    await tester.tap(find.text('Cloud'));
    await tester.pumpAndSettle();
    expect(model.enables, 0);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(saved, AssistanceChoice.cloud);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(screen());
    expect(find.text('Cloud'), findsOneWidget);
    expect(tester.widget<RadioListTile<AssistanceChoice>>(
      find.widgetWithText(RadioListTile<AssistanceChoice>, 'Cloud'),
    ).groupValue, AssistanceChoice.cloud);
    expect(model.enables, 0);
  });

  testWidgets('Qwen requires explicit enable and None disables it', (tester) async {
    final model = _Model();
    addTearDown(model.dispose);
    AssistanceChoice? saved;
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: SetupStep.assistance, offlineModel: model,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, saveAssistanceChoice = false}) async {
        saved = assistanceChoice;
      },
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
    )));
    await tester.tap(find.text('On-device Qwen'));
    await tester.pumpAndSettle();
    expect(model.enables, 0);
    await tester.ensureVisible(find.text('Offline AI'));
    await tester.tap(find.text('Offline AI'));
    await tester.pumpAndSettle();
    expect(model.enables, 1);
    await tester.ensureVisible(find.text('None'));
    await tester.tap(find.text('None'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Continue'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(model.disables, 1);
    expect(saved, AssistanceChoice.none);
  });
}

