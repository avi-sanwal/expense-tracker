import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/import_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final class _SampleFile extends PlatformFile {
  @override
  String get name => 'statement.csv';

  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(utf8.encode(
        'Date,Description,Amount\n2026-01-01,Sample One,10\n2026-01-02,Sample Two,20\n',
      ));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SamplePicker extends FilePickerPlatform {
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
  }) async => _SampleFile();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a failed import leaves no partial transaction rows', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    final rows = <List<Object?>>[];
    var inserts = 0;
    var transactionStart = 0;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    FilePickerPlatform.instance = _SamplePicker();
    databaseFactory = databaseFactorySqflitePlugin;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(databaseChannel, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>?;
      final sql = arguments?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') {
            return [{'user_version': 1}];
          }
          if (sql.contains('FROM transactions')) {
            return [{'id': 1}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) transactionStart = rows.length;
          if (sql == 'ROLLBACK') rows.removeRange(transactionStart, rows.length);
          return null;
        case 'insert':
          inserts++;
          if (inserts == 2) {
            throw PlatformException(code: 'sqlite_error', message: 'Storage unavailable');
          }
          rows.add(List<Object?>.from(arguments?['arguments'] as List));
          return inserts;
        default:
          throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = oldPicker;
      databaseFactory = oldFactory;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(databaseChannel, null);
    });

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ImportScreen(onImported: () {}))));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    expect(find.text('Column Mapper'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    await tester.scrollUntilVisible(
      find.text('Confirm & Import Locally'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Confirm & Import Locally'));
    await tester.pumpAndSettle();

    expect(rows, isEmpty);
    await tester.scrollUntilVisible(
      find.textContaining('Import failed'),
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Import failed'), findsOneWidget);
  });
}
