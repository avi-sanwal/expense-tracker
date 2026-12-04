import 'dart:convert';
import 'dart:async';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/ui/screens/setup_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final class _SampleFile extends PlatformFile {
  @override
  String get name => 'sample.csv';
  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(utf8.encode(
    'Date,Description,Debit (INR)\n2026-01-02,Sample Shop,24.51\n',
  ));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle, String? initialDirectory, FileType type = FileType.any,
    List<String>? allowedExtensions, Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0, AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(), LinuxOptions linuxOptions = const LinuxOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(), WebOptions webOptions = const WebOptions(),
  }) async => _SampleFile();
}

void main() {
  testWidgets('setup opens local statement preview and preserves step on return', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    FilePickerPlatform.instance = _Picker();
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final commitGate = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'insert':
          if (sql.contains('INTO ledger_entries')) {
            await commitGate.future;
            return 1;
          }
          throw StateError('Unexpected insert');
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
      }
      throw StateError('Unexpected database operation');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = oldFactory;
      FilePickerPlatform.instance = oldPicker;
    });
    var savedStep = SetupStep.statement;
    var actionable = false;
    var finishedWithReview = false;
    var finishedDirectly = false;
    Widget screen() => MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: savedStep,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async { savedStep = step; },
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async { finishedDirectly = true; },
      hasReviewItems: () async => actionable,
      onFinishAndReview: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {
        finishedWithReview = true;
      },
    ));
    await tester.pumpWidget(screen());
    await tester.tap(find.text('Choose statement'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final preview = find.text('1 entries to review');
    await tester.scrollUntilVisible(preview, 150);
    expect(preview, findsOneWidget);
    final import = find.text('Import 1 transaction');
    await tester.scrollUntilVisible(import, 150);
    await tester.tap(import);
    await tester.pump();
    expect(find.text('Importing...'), findsOneWidget);
    await tester.pageBack();
    await tester.pump();
    expect(find.text('Import statement'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Import statement'), findsOneWidget);
    commitGate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Imported 1 transactions locally.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(savedStep, SetupStep.statement);
    await tester.tap(find.text('Skip statement'));
    await tester.pumpAndSettle();
    expect(savedStep, SetupStep.targets);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Finish and review'), findsNothing);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    actionable = true;
    await tester.tap(find.text('Choose statement'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final secondImport = find.text('Import 1 transaction');
    await tester.scrollUntilVisible(secondImport, 150);
    await tester.tap(secondImport);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip statement'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Finish setup'));
    await tester.tap(find.text('Finish setup'));
    await tester.pumpAndSettle();
    expect(finishedDirectly, isTrue);
    expect(finishedWithReview, isFalse);
    await tester.ensureVisible(find.text('Finish and review'));
    await tester.tap(find.text('Finish and review'));
    await tester.pumpAndSettle();
    expect(finishedWithReview, isTrue);
  });

  testWidgets('ordinary completion does not request review without an import', (tester) async {
    var finished = false;
    var review = false;
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: SetupStep.options,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async { finished = true; },
      onFinishAndReview: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async { review = true; },
      hasReviewItems: () async => false,
    )));
    await tester.pumpAndSettle();
    expect(find.text('Finish and review'), findsNothing);
    await tester.tap(find.text('Finish setup'));
    await tester.pumpAndSettle();
    expect(finished, isTrue);
    expect(review, isFalse);
  });

  testWidgets('resumed final setup offers review when actionable items exist', (tester) async {
    var review = false;
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: SetupStep.options,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      onFinishAndReview: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async { review = true; },
      hasReviewItems: () async => true,
    )));
    await tester.pumpAndSettle();
    expect(find.text('Finish setup'), findsOneWidget);
    await tester.tap(find.text('Finish and review'));
    await tester.pumpAndSettle();
    expect(review, isTrue);
  });

  testWidgets('review check announces progress without blocking Finish', (tester) async {
    final semantics = tester.ensureSemantics();
    final check = Completer<bool>();
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: SetupStep.options,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      onFinishAndReview: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      hasReviewItems: () => check.future,
    )));
    expect(find.text('Checking for entries to review...'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Finish setup')).onPressed, isNotNull);
    expect(find.text('Finish and review'), findsNothing);
    check.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Checking for entries to review...'), findsNothing);
    expect(find.text('Finish and review'), findsOneWidget);
    await tester.ensureVisible(find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.label == 'Entries are ready to review.'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Entries are ready to review.'), findsOneWidget);
    final status = tester.widget<Semantics>(find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.label == 'Entries are ready to review.'));
    expect(status.properties.liveRegion, isTrue);
    semantics.dispose();
  });

  testWidgets('review check announces when there are no entries', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: SetupStep.options,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      hasReviewItems: () async => false,
    )));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.label == 'No entries need review.'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('No entries need review.'), findsOneWidget);
    final status = tester.widget<Semantics>(find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.label == 'No entries need review.'));
    expect(status.properties.liveRegion, isTrue);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Finish setup')).onPressed, isNotNull);
    semantics.dispose();
  });

  testWidgets('failed review check explains that review is available later', (tester) async {
    await tester.pumpWidget(MaterialApp(home: SetupScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, telemetryRecipient: null,
      initialStep: SetupStep.options,
      onProgress: ({required step, monthlyLimit, yearlyLimit, assistanceChoice, required saveAssistanceChoice}) async {},
      onFinish: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      onFinishAndReview: ({required monthlyLimit, required yearlyLimit, required telemetryEnabled}) async {},
      hasReviewItems: () async => throw StateError('private'),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Could not check Review. You can review entries later.'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Finish setup')).onPressed, isNotNull);
  });
}
