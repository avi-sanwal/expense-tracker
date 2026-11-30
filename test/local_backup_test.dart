import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_log_app/models/local_backup.dart';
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
  }) async => _BackupFile(contents);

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

Future<void> _tapSettingsAction(WidgetTester tester, String text) async {
  final action = find.text(text);
  await tester.scrollUntilVisible(
    action,
    250,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(action.hitTestable());
  await tester.pumpAndSettle();
}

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

  testWidgets('backup saves a portable JSON file and restore requires confirmation', (
    tester,
  ) async {
    await HeuristicCategoriser.loadFromAsset();
    final picker = _BackupPicker(_sampleBackup());
    final originalPicker = FilePickerPlatform.instance;
    final originalFactory = databaseFactoryOrNull;
    final sqlOperations = <String>[];
    var rejectBatch = false;
    var updates = 0;
    const databaseChannel = MethodChannel('com.tekartik.sqflite');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    FilePickerPlatform.instance = picker;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(databaseChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 3}];
          if (sql.contains('FROM transactions')) return [_sampleTransaction];
          if (sql.contains('FROM learned_rules')) {
            return [
              {'keyword': 'sample', 'category': 'Other', 'origin': 'user_owned'},
              {
                'keyword': 'blue finch',
                'category': 'Shopping',
                'origin': 'model_generated',
              },
            ];
          }
          if (sql.contains('FROM targets')) {
            return [{'monthly_limit': 25000.0, 'yearly_limit': 300000.0}];
          }
          throw StateError('Unexpected query: $sql');
        case 'execute':
          sqlOperations.add(sql);
          return null;
        case 'batch':
          if (rejectBatch) {
            throw PlatformException(code: 'sqlite_error', message: 'Storage unavailable');
          }
          final operations = args?['operations'] as List;
          sqlOperations.addAll(
            operations.map((operation) => (operation as Map)['sql'] as String),
          );
          return null;
        default:
          throw StateError('Unexpected database call: ${call.method}');
      }
    });
    addTearDown(() {
      FilePickerPlatform.instance = originalPicker;
      databaseFactory = originalFactory;
      messenger.setMockMethodCallHandler(databaseChannel, null);
    });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsScreen(
          monthlyLimit: 25000,
          yearlyLimit: 300000,
          onUpdated: () => updates++,
        ),
      ),
    ));

    await _tapSettingsAction(tester, 'Save backup file');
    final exported = jsonDecode(utf8.decode(picker.savedBytes!)) as Map;
    expect(exported['version'], 2);
    expect(exported['transactions'], [_sampleTransaction]);
    expect(exported['learned_rules'], {'sample': 'Other'});
    expect(exported['model_generated_rules'], {'blue finch': 'Shopping'});
    expect(exported['targets'], {'monthly': 25000.0, 'yearly': 300000.0});
    expect(sqlOperations, contains(startsWith('ALTER TABLE learned_rules ADD COLUMN origin')));
    sqlOperations.clear();

    await _tapSettingsAction(tester, 'Restore from backup');
    expect(find.text('Review backup restore'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('1 transaction'), findsOneWidget);
    expect(sqlOperations, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sqlOperations, isEmpty);
    expect(updates, 0);

    picker.contents = _sampleBackup(timestamp: '2026-02-31T12:00:00.000');
    await _tapSettingsAction(tester, 'Restore from backup');
    expect(find.text('Review backup restore'), findsNothing);
    expect(find.textContaining('Invalid backup'), findsOneWidget);
    expect(sqlOperations, isEmpty);

    picker.contents = _sampleBackup(modelGeneratedRules: {'blue finch': 'Shopping'});
    rejectBatch = true;
    await _tapSettingsAction(tester, 'Restore from backup');
    await tester.tap(find.text('Replace local data'));
    await tester.pumpAndSettle();
    expect(sqlOperations, [startsWith('BEGIN'), 'ROLLBACK']);
    expect(updates, 0);

    sqlOperations.clear();
    rejectBatch = false;
    await _tapSettingsAction(tester, 'Restore from backup');
    await tester.tap(find.text('Replace local data'));
    await tester.pumpAndSettle();
    expect(sqlOperations.first, startsWith('BEGIN'));
    expect(sqlOperations, contains('DELETE FROM analytics_queue WHERE transaction_id IS NOT NULL'));
    expect(sqlOperations, contains('DELETE FROM transactions'));
    expect(sqlOperations, contains('DELETE FROM learned_rules'));
    expect(sqlOperations.where((sql) => sql.startsWith('INSERT INTO learned_rules')), hasLength(2));
    expect(sqlOperations.last, 'COMMIT');
    expect(updates, 1);
  });
}
