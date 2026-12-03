import 'dart:convert';

import 'package:expense_log_app/core/logging/app_logger.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/import_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

const _privateFailure = 'PRIVATE_STATEMENT_FAILURE_847261';

final class _StatementFile extends PlatformFile {
  _StatementFile({this.failure});

  final String? failure;

  @override
  String get name => 'statement.csv';

  @override
  Future<Uint8List> readAsBytes() async {
    final failure = this.failure;
    if (failure != null) throw FormatException(failure);
    return Uint8List.fromList(utf8.encode(
      'Date,Description,Amount\n2026-01-01,Sample purchase,10\n',
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StatementPicker extends FilePickerPlatform {
  _StatementPicker(this.file);

  PlatformFile file;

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
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('import open, preview, and commit errors do not expose exception text',
      (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final previousPicker = FilePickerPlatform.instance;
    final previousFactory = databaseFactoryOrNull;
    final picker = _StatementPicker(_StatementFile(failure: _privateFailure));
    var failPreview = false;
    var failCommit = false;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    FilePickerPlatform.instance = picker;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_accounts')) return [{
            'id': 'bank', 'type': 'bankSavings', 'currency': 'INR',
            'institution': 'Sample Bank', 'alias': null, 'suffix': null,
          }];
          if (sql.contains('FROM ledger_entries') && failPreview) {
            throw PlatformException(code: 'sqlite_error', message: _privateFailure);
          }
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': 1};
          return null;
        case 'insert':
          if (failCommit) {
            throw PlatformException(code: 'sqlite_error', message: _privateFailure);
          }
          return 1;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = previousPicker;
      databaseFactory = previousFactory;
      messenger.setMockMethodCallHandler(databaseChannel, null);
    });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ImportScreen(onImported: () {})),
    ));

    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    expect(
      find.text('Import failed. Could not open or read the selected file. Check the file and try again.'),
      findsOneWidget,
    );
    expect(find.textContaining(_privateFailure), findsNothing);
    expect(
      AppLogger.entries.map((entry) => entry.formatLine()).join('\n'),
      allOf(
        contains('Statement file load failed'),
        isNot(contains(_privateFailure)),
      ),
    );

    picker.file = _StatementFile();
    AppLogger.clear();
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final account = find.text('Unassigned');
    await tester.scrollUntilVisible(account, 150, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(account.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sample Bank · bankSavings').last.hitTestable());
    await tester.pumpAndSettle();
    failPreview = true;
    final currency = find.text('Amounts are in INR');
    await tester.scrollUntilVisible(currency, -150, scrollable: find.byType(Scrollable).first);
    await tester.tap(currency.hitTestable());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Choose CSV or Excel File'), -150,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(
      find.text('Preview error: Could not build the preview. Check your column choices or try another file.'),
      findsOneWidget,
    );
    expect(find.textContaining(_privateFailure), findsNothing);
    expect(
      AppLogger.entries.map((entry) => entry.formatLine()).join('\n'),
      allOf(
        contains('Preview generation failed'),
        isNot(contains(_privateFailure)),
      ),
    );

    failPreview = false;
    AppLogger.clear();
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    final importButton = find.text('Import 1 transaction');
    await tester.scrollUntilVisible(
      importButton,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(importButton);
    expect(importButton, findsOneWidget);
    failCommit = true;
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    final failureBanner = find.text('Import failed. No transactions were saved.');
    await tester.scrollUntilVisible(
      failureBanner,
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(failureBanner, findsOneWidget);
    expect(find.textContaining(_privateFailure), findsNothing);
    expect(
      AppLogger.entries.map((entry) => entry.formatLine()).join('\n'),
      allOf(
        contains('Statement import failed'),
        isNot(contains(_privateFailure)),
      ),
    );
  });
}
