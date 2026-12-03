import 'dart:convert';

import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/import_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final class _SampleFile extends PlatformFile {
  _SampleFile({this.largeAmount = false, this.accountMetadata = false});

  final bool largeAmount;
  final bool accountMetadata;
  @override
  String get name => 'statement.csv';

  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(utf8.encode(
    (accountMetadata ? 'Statement account ending,0042\n' : '') + (largeAmount
    ? 'Date,Description,Debit (INR)\n2026-01-02,Sample Shop,90071992547409.93\n'
    :
    'Date,Description,Debit (INR)\n'
    '2026-01-02,Sample Shop,24.51\n'
    '2026-01-03,Account 123456789,12.00\n'
    '2026-01-04,person@samplebank,8.00\n'),
  ));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _SamplePicker extends FilePickerPlatform {
  _SamplePicker({this.largeAmount = false, this.accountMetadata = false});

  final bool largeAmount;
  final bool accountMetadata;
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _SampleFile(largeAmount: largeAmount, accountMetadata: accountMetadata);
}

void main() {
  testWidgets('statement account metadata selects a unique account and leaves collisions unassigned', (tester) async {
    final previousPicker = FilePickerPlatform.instance;
    final previousFactory = databaseFactoryOrNull;
    FilePickerPlatform.instance = _SamplePicker(accountMetadata: true);
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var mode = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return [
            {'id': 'a', 'type': 'bankSavings', 'currency': 'INR', 'alias': 'Sample A', 'institution': null, 'suffix': mode < 2 ? '0042' : null},
            if (mode == 1 || mode == 3) {'id': 'b', 'type': 'bankCurrent', 'currency': 'INR', 'alias': 'Sample B', 'institution': null, 'suffix': '0042'},
          ];
          if (sql.contains('FROM ledger_instruments') && mode >= 2) return [
            {'id': 'card', 'account_id': 'a', 'kind': 'debitCard', 'alias': null, 'institution': null, 'suffix': '0042'},
          ];
          return <Map<String, Object?>>[];
        case 'execute': return null;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = previousPicker;
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ImportScreen(onImported: () {}))));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Statement account ending 0042'), 150);
    expect(find.text('Sample A · bankSavings'), findsOneWidget);
    for (mode = 1; mode <= 3; mode++) {
      await tester.scrollUntilVisible(find.text('Choose CSV or Excel File'), -150);
      await tester.tap(find.text('Choose CSV or Excel File'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Statement account ending 0042'), 150);
      if (mode == 2) {
        expect(find.text('Sample A · bankSavings'), findsOneWidget);
      } else {
        expect(find.text('Multiple accounts match. Choose an account or leave it unassigned.'), findsOneWidget);
        expect(find.text('Unassigned'), findsOneWidget);
      }
    }
  });

  testWidgets('statement preview displays exact paise beyond double precision', (tester) async {
    final previousPicker = FilePickerPlatform.instance;
    final previousFactory = databaseFactoryOrNull;
    FilePickerPlatform.instance = _SamplePicker(largeAmount: true);
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'execute': return null;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = previousPicker;
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ImportScreen(onImported: () {}))));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final preview = find.text('1 entries to review');
    await tester.scrollUntilVisible(preview, 150);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(find.text('-₹9,00,71,99,25,47,409.93'), findsOneWidget);
  });

  testWidgets('statement commit saves the exact debit and source date', (
    tester,
  ) async {
    await HeuristicCategoriser.loadFromAsset();
    final previousPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _SamplePicker();
    addTearDown(() => FilePickerPlatform.instance = previousPicker);
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    final ledgerRows = <Map<String, Object?>>[];
    var legacyInserts = 0;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'insert':
          final insert = RegExp(
            r'^INSERT(?: OR \w+)? INTO (\w+)\s*\(([^)]+)\)\s*VALUES\s*\(([^)]+)\)',
            caseSensitive: false,
          ).firstMatch(sql);
          if (insert?.group(1) == 'transactions') legacyInserts++;
          if (insert?.group(1) == 'ledger_entries') {
            final columns = insert!.group(2)!.split(',').map((part) => part.trim());
            final expressions = insert.group(3)!.split(',');
            final values = List<Object?>.from(args?['arguments'] as List? ?? []);
            var valueIndex = 0;
            ledgerRows.add(Map.fromIterables(columns, expressions.map((part) {
              if (part.trim() == '?') return values[valueIndex++];
              if (part.trim().toUpperCase() == 'NULL') return null;
              throw StateError('Unexpected insert value expression.');
            })));
          }
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });

    var completed = false;
    var reviewRequested = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ImportScreen(
        onImported: () => completed = true,
        onReviewRequested: () => reviewRequested = true,
      )),
    ));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final preview = find.text('3 entries to review');
    await tester.scrollUntilVisible(preview, 150);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(find.text('Sample Shop'), findsOneWidget);
    expect(find.textContaining('123456789'), findsNothing);
    expect(find.textContaining('person@samplebank'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    final import = find.text('Import 3 transactions');
    await tester.scrollUntilVisible(import, 150);
    expect(ledgerRows, isEmpty);
    expect(legacyInserts, 0);
    await tester.tap(import);
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(find.text('Imported 3 transactions locally.'), findsOneWidget);
    expect(legacyInserts, 0, reason: 'Statement commit must use the ledger');
    expect(ledgerRows, hasLength(3));
    final row = ledgerRows.first;
    expect(row['merchant_label'], 'Sample Shop');
    expect(ledgerRows[1]['merchant_label'], isNull);
    expect(ledgerRows[2]['merchant_label'], isNull);
    expect(row['minor_units'], isA<int>());
    expect(row['minor_units'], -2451);
    expect(row['currency_code'], 'INR');
    expect(row['currency_precision'], 2);
    expect(row['source'], 'statement');
    expect(row['source_date'], '2026-01-02');
    expect(row['source_date_precision'], 'calendarDate');
    await tester.tap(find.text('Review').last);
    await tester.pumpAndSettle();
    expect(reviewRequested, isTrue);
  });
}
