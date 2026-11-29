import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/import_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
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

class _SampleDatabaseFactory implements DatabaseFactory {
  _SampleDatabaseFactory(this.db);
  final _SampleDatabase db;

  @override
  Future<String> getDatabasesPath() async => '/sample';

  @override
  Future<Database> openDatabase(String path, {OpenDatabaseOptions? options}) async => db;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SampleDatabase implements Database {
  final rows = <Map<String, Object?>>[];
  int inserts = 0;

  @override
  Future<List<Map<String, Object?>>> query(String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async => [];

  @override
  Future<int> insert(String table, Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    inserts++;
    if (inserts == 2) throw StateError('Storage unavailable');
    rows.add(Map.of(values));
    return inserts;
  }

  @override
  Future<T> transaction<T>(Future<T> Function(Transaction txn) action, {bool? exclusive}) async {
    final original = List<Map<String, Object?>>.of(rows);
    try {
      return await action(_SampleTransaction(this));
    } catch (_) {
      rows..clear()..addAll(original);
      rethrow;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SampleTransaction implements Transaction {
  _SampleTransaction(this.db);
  final _SampleDatabase db;

  @override
  Future<int> insert(String table, Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) => db.insert(table, values, nullColumnHack: nullColumnHack, conflictAlgorithm: conflictAlgorithm);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a failed import leaves no partial transaction rows', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactory;
    final db = _SampleDatabase();
    FilePickerPlatform.instance = _SamplePicker();
    databaseFactory = _SampleDatabaseFactory(db);
    addTearDown(() {
      FilePickerPlatform.instance = oldPicker;
      databaseFactory = oldFactory;
    });

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ImportScreen(onImported: () {}))));
    await tester.tap(find.text('Choose CSV or Excel File'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Confirm & Import Locally'));
    await tester.tap(find.text('Confirm & Import Locally'));
    await tester.pumpAndSettle();

    expect(db.rows, isEmpty);
    expect(find.textContaining('Import failed'), findsOneWidget);
  });
}
