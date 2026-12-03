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
        'Date,Description,Amount,Reversal\n'
        '2026-01-01,Sample One,10,\n'
        '2026-01-02,Sample Two,20,\n'
        '2026-01-03,Sample Shop,,30\n'
        'invalid,Sample Invalid,40,\n',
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

  testWidgets('preview reflects mapping and duplicates before an atomic import', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    final rows = <List<Object?>>[];
    var inserts = 0;
    var transactionStart = 0;
    var rejectSecondInsert = true;
    var lateMatch = false;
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
            final amount = (arguments?['arguments'] as List).first;
            if (amount == 10 || (amount == 20 && lateMatch)) return [{'id': 1}];
          }
          return <Map<String, Object?>>[];
        case 'execute':
          if (sql.startsWith('BEGIN')) transactionStart = rows.length;
          if (sql == 'ROLLBACK') rows.removeRange(transactionStart, rows.length);
          return null;
        case 'insert':
          inserts++;
          if (rejectSecondInsert && inserts == 2) {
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
      find.text('Import 2 transactions'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('2 invalid rows'), findsOneWidget);
    await tester.ensureVisible(find.text('2 invalid rows'));
    await tester.tap(find.text('2 invalid rows'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Row 5:'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    final creditColumn = find.byKey(const Key('statement-credit-column'));
    await tester.ensureVisible(creditColumn);
    await tester.tap(creditColumn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Amount').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Choose a different statement column for each field.'), findsOneWidget);
    expect(find.text('Import 2 transactions'), findsNothing);

    await tester.ensureVisible(creditColumn);
    await tester.tap(creditColumn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reversal').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Import 3 transactions'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('1 likely duplicate'), findsOneWidget);
    expect(find.text('1 invalid row'), findsOneWidget);
    await tester.ensureVisible(find.text('1 likely duplicate'));
    await tester.tap(find.text('1 likely duplicate'));
    await tester.pumpAndSettle();
    expect(find.text('Sample One'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Import 2 transactions'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('2 ready to import'));
    await tester.tap(find.text('2 ready to import'));
    await tester.pumpAndSettle();
    expect(find.text('Sample Shop'), findsOneWidget);
    expect(find.textContaining(' · refund · '), findsOneWidget);
    expect(find.text('Sample One'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Import 2 transactions'));
    await tester.tap(find.text('Import 2 transactions'));
    await tester.pumpAndSettle();

    expect(inserts, 2);
    expect(rows, isEmpty);
    await tester.scrollUntilVisible(
      find.textContaining('Import failed'),
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Import failed'), findsOneWidget);

    rejectSecondInsert = false;
    final skipDuplicates = find.byType(SwitchListTile);
    await tester.scrollUntilVisible(skipDuplicates, 200);
    await tester.pumpAndSettle();
    await tester.tap(skipDuplicates.hitTestable());
    await tester.pumpAndSettle();
    final importAll = find.text('Import 3 transactions');
    await tester.scrollUntilVisible(importAll, 200);
    await tester.pumpAndSettle();
    lateMatch = true;
    await tester.tap(importAll.hitTestable());
    await tester.pumpAndSettle();
    expect(rows, isEmpty, reason: 'a changed preview cannot commit any rows');
    expect(find.textContaining('Review the refreshed preview'), findsOneWidget);
    expect(find.text('2 likely duplicates'), findsOneWidget);
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(importAll, 150);
    await tester.pumpAndSettle();
    await tester.tap(importAll.hitTestable());
    await tester.pumpAndSettle();
    expect(rows, hasLength(3));
    expect(rows.map((row) => row.last), [1, 1, 0],
        reason: 'included duplicate candidates remain excluded from totals pending review');
  });
}
