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

typedef BackupStreamChooser = Future<Stream<List<int>>?> Function();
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
      final stream = await chooseStream();
      if (stream == null) return null;
      return await V1Backup.read(stream);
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

Future<bool> _saveWithPicker(Uint8List bytes) async =>
    await FilePicker.saveFile(
      fileName: 'expense-log-backup.json',
      mimeType: 'application/json',
      bytes: bytes,
    ) != null;
