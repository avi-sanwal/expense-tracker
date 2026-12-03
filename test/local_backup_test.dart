import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/models/local_backup.dart';
import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/modules/categorisation/heuristic_categoriser.dart';
import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final class _BackupFile extends PlatformFile {
  _BackupFile(this.contents);

  final String contents;

  @override
  String get name => 'backup.json';

  @override
  Stream<Uint8List> readAsByteStream() =>
      Stream.value(Uint8List.fromList(utf8.encode(contents)));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _BackupPicker extends FilePickerPlatform {
  _BackupPicker(this.contents);

  String contents;
  Uint8List? savedBytes;
  int pickCount = 0;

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
  }) async { pickCount++; return _BackupFile(contents); }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    savedBytes = bytes;
    return Uri.file(fileName);
  }
}

const _legacySampleTransaction = {
  'id': 12,
  'amount': 42.50,
  'type': 'expense',
  'merchant': 'Sample Shop',
  'source': 'manual',
  'timestamp': '2026-01-01T12:00:00.000',
  'auto_category': 'Other',
  'final_category': 'Other',
  'is_corrected': 0,
  'needs_review': 1,
};

const _sampleTransaction = {
  ..._legacySampleTransaction,
  'possible_duplicate': 1,
};

String _sampleBackup({
  String type = 'expense',
  bool legacy = false,
  String merchant = 'Sample Shop',
  String timestamp = '2026-01-01T12:00:00.000',
  Map<String, String>? modelGeneratedRules,
}) => jsonEncode({
  if (modelGeneratedRules != null) 'version': 2,
  'exported_at': '2026-01-01T12:00:00.000',
  'targets': {'monthly': 25000, 'yearly': 300000},
  'learned_rules': {'sample': 'Other'},
  if (modelGeneratedRules != null) 'model_generated_rules': modelGeneratedRules,
  'transactions': [
    {
      ...(legacy ? _legacySampleTransaction : _sampleTransaction),
      'type': type,
      'merchant': merchant,
      'timestamp': timestamp,
    },
  ],
});

void main() {
  test('backup preserves duplicate review flags and opens legacy transactions', () async {
    final current = await LocalBackup.read(Stream.value(utf8.encode(_sampleBackup())));
    final legacy = await LocalBackup.read(Stream.value(utf8.encode(_sampleBackup(legacy: true, merchant: ''))));

    expect(current.transactions.single.possibleDuplicate, isTrue);
    expect(legacy.transactions.single.possibleDuplicate, isFalse);
    expect(legacy.transactions.single.merchant, isEmpty);
    expect(legacy.modelGeneratedRules, isEmpty);
    await expectLater(
      LocalBackup.read(Stream.value(utf8.encode(_sampleBackup(type: 'unknown')))),
      throwsFormatException,
    );
    await expectLater(
      LocalBackup.read(Stream.value(utf8.encode(
        _sampleBackup(timestamp: '2026-02-28T99:00:00.000Z'),
      ))),
      throwsFormatException,
    );
  });
  testWidgets('legacy backup repository retains export and atomic restore behavior', (tester) async {
    await HeuristicCategoriser.loadFromAsset();
    final oldFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final operations = <String>[];
    var rejectBatch = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM transactions')) return [_sampleTransaction];
          if (sql.contains('FROM learned_rules')) return [
            {'keyword': 'sample', 'category': 'Other', 'origin': 'user_owned'},
            {'keyword': 'blue finch', 'category': 'Shopping', 'origin': 'model_generated'},
          ];
          if (sql.contains('FROM targets')) return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          throw StateError('Unexpected query: $sql');
        case 'execute': operations.add(sql); return null;
        case 'batch':
          if (rejectBatch) throw PlatformException(code: 'sqlite_error');
          operations.addAll((args?['operations'] as List).map((op) => (op as Map)['sql'] as String));
          return null;
        default: throw StateError('Unexpected database operation: ${call.method}');
      }
    });
    addTearDown(() {
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final exported = jsonDecode(await AppDatabase.instance.exportAsJson()) as Map;
    expect(exported['version'], 2);
    expect(exported['transactions'], [_sampleTransaction]);
    expect(exported['learned_rules'], {'sample': 'Other'});
    expect(exported['model_generated_rules'], {'blue finch': 'Shopping'});
    expect(exported['targets'], {'monthly': 25000.0, 'yearly': 300000.0});
    final backup = await LocalBackup.read(Stream.value(utf8.encode(
      _sampleBackup(modelGeneratedRules: {'blue finch': 'Shopping'}),
    )));
    operations.clear();
    rejectBatch = true;
    await expectLater(AppDatabase.instance.replaceFromBackup(backup), throwsA(isA<DatabaseException>()));
    expect(operations, [startsWith('BEGIN'), 'ROLLBACK']);
    operations.clear();
    rejectBatch = false;
    await AppDatabase.instance.replaceFromBackup(backup);
    expect(operations.first, startsWith('BEGIN'));
    expect(operations, contains('DELETE FROM analytics_queue WHERE transaction_id IS NOT NULL'));
    expect(operations, contains('DELETE FROM transactions'));
    expect(operations, contains('DELETE FROM learned_rules'));
    expect(operations.where((sql) => sql.startsWith('INSERT INTO learned_rules')), hasLength(2));
    expect(operations.last, 'COMMIT');
  });
  testWidgets('backup and restore stay unavailable without legacy data access', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final oldFactory = databaseFactoryOrNull;
    final picker = _BackupPicker(_sampleBackup());
    FilePickerPlatform.instance = picker;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final operations = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      if (sql.isNotEmpty) operations.add(sql);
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
      FilePickerPlatform.instance = oldPicker;
      databaseFactory = oldFactory;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, onUpdated: () {},
    ))));
    final save = find.widgetWithText(OutlinedButton, 'Save backup file');
    await tester.scrollUntilVisible(save, 250, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(save).onPressed, isNull);
    final restore = find.widgetWithText(OutlinedButton, 'Restore from backup');
    await tester.ensureVisible(restore);
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(restore).onPressed, isNull);
    expect(find.textContaining('Backup and restore are unavailable'), findsOneWidget);
    await tester.tap(save, warnIfMissed: false);
    await tester.tap(restore, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(picker.savedBytes, isNull);
    expect(picker.pickCount, 0);
    expect(operations.where((sql) => sql.contains('transactions')), isEmpty);
    expect(operations.where((sql) => RegExp(r'^(INSERT|UPDATE|DELETE)', caseSensitive: false).hasMatch(sql)), isEmpty);
    expect(find.text('Backup file saved.'), findsNothing);
    expect(find.textContaining('Backup restored.'), findsNothing);
  });
}
