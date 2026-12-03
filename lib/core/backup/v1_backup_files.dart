import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../../models/v1_backup.dart';

/// The selected document is unavailable or could not be read or saved.
class BackupFileUnavailable implements Exception {
  const BackupFileUnavailable();
}

class BackupInput {
  const BackupInput({required this.stream, required this.release});
  final Stream<List<int>> stream;
  final Future<void> Function() release;
}

typedef BackupStreamChooser = Future<BackupInput?> Function();
typedef BackupFileSaver = Future<bool> Function(Uint8List bytes);

/// The chooser must provide a bounded source without an unbounded cache copy.
class V1BackupFiles {
  const V1BackupFiles({required this.chooseStream, this.saveFile = _saveWithPicker});

  final BackupStreamChooser chooseStream;
  final BackupFileSaver saveFile;

  /// Returns false only when the user cancels the destination picker.
  Future<bool> save(V1Backup backup) async {
    try {
      final bytes = Uint8List.fromList(utf8.encode(backup.encode()));
      if (bytes.length > V1Backup.maxBytes) throw const FormatException('Backup exceeds size limit.');
      return await saveFile(bytes);
    } on PlatformException {
      throw const BackupFileUnavailable();
    } on MissingPluginException {
      throw const BackupFileUnavailable();
    } on FileSystemException {
      throw const BackupFileUnavailable();
    }
  }

  /// Returns null only when the user cancels; malformed data throws FormatException.
  Future<V1Backup?> choose() async {
    try {
      final input = await chooseStream();
      if (input == null) return null;
      try {
        return await V1Backup.read(input.stream);
      } finally {
        await input.release();
      }
    } on FormatException {
      throw const FormatException('Invalid backup file.');
    } on PlatformException {
      throw const BackupFileUnavailable();
    } on MissingPluginException {
      throw const BackupFileUnavailable();
    } on FileSystemException {
      throw const BackupFileUnavailable();
    }
  }
}

const _backupChannel = MethodChannel('com.expenselog/backup_document');

/// Opens a bounded Android document copy owned by the native reader.
Future<BackupInput?> chooseAndroidBackup() async {
  try {
    final picked = await _backupChannel.invokeMapMethod<String, Object?>('pick');
    if (picked?['status'] == 'cancelled') return null;
    final path = picked?['path'];
    if (picked?['status'] != 'ready' || path is! String || path.isEmpty) {
      throw const BackupFileUnavailable();
    }
    return BackupInput(
      stream: File(path).openRead(),
      release: () async {
        try {
          final result = await _backupChannel.invokeMapMethod<String, Object?>('release', {'path': path});
          if (result?['status'] != 'released') throw const BackupFileUnavailable();
        } on PlatformException {
          throw const BackupFileUnavailable();
        } on MissingPluginException {
          throw const BackupFileUnavailable();
        }
      },
    );
  } on PlatformException {
    throw const BackupFileUnavailable();
  } on MissingPluginException {
    throw const BackupFileUnavailable();
  }
}

Future<bool> _saveWithPicker(Uint8List bytes) async =>
    await FilePicker.saveFile(
      fileName: 'expense-log-backup.json',
      mimeType: 'application/json',
      bytes: bytes,
    ) != null;
