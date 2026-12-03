import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import '../../models/v1_backup.dart';
import '../../models/v1_backup_preflight.dart';
import '../../modules/categories/built_in_category_catalog.dart';

enum RestoreFailure { busy, invalidBackup, pauseNotifications, pauseTelemetry, clearSelection, replace, reload, resume }

typedef RestoreResult = ({
  RestoreFailure? failure,
  bool selectionClearAttempted,
  bool selectionCleared,
  bool dataReplaced,
  bool resumed,
});

/// Coordinates app-owned activity around a previously decoded backup restore.
class RestoreCoordinator {
  RestoreCoordinator({
    required this.catalog,
    required this.pauseNotifications,
    required this.pauseTelemetry,
    required this.clearSelectedApps,
    required this.replace,
    required this.reload,
    required this.resume,
  });

  final BuiltInCategoryCatalog catalog;
  final Future<void> Function() pauseNotifications;
  final Future<void> Function() pauseTelemetry;
  final Future<void> Function() clearSelectedApps;
  final Future<void> Function(V1Backup backup) replace;
  final Future<void> Function() reload;
  final Future<void> Function({required bool selectionClearAttempted,
    required bool selectionCleared, required bool dataReplaced, required bool reloadSucceeded}) resume;
  bool _active = false;

  Future<RestoreResult> restore(V1Backup backup) async {
    if (_active) return (failure: RestoreFailure.busy, selectionClearAttempted: false,
        selectionCleared: false, dataReplaced: false, resumed: false);
    _active = true;
    var attempted = false;
    var cleared = false;
    var replaced = false;
    var reloaded = false;
    var resumed = false;
    RestoreFailure? failure;
    try {
      try {
        validateV1BackupForRestore(backup, catalog);
      } on FormatException {
        return (failure: RestoreFailure.invalidBackup, selectionClearAttempted: false,
          selectionCleared: false, dataReplaced: false, resumed: true);
      }
      try {
        if (!await _attempt(pauseNotifications)) {
          failure = RestoreFailure.pauseNotifications;
        } else if (!await _attempt(pauseTelemetry)) {
          failure = RestoreFailure.pauseTelemetry;
        } else {
          attempted = true;
          if (!await _attempt(clearSelectedApps)) {
            failure = RestoreFailure.clearSelection;
          } else {
            cleared = true;
            if (!await _attempt(() => replace(backup))) {
              failure = RestoreFailure.replace;
            } else {
              replaced = true;
              reloaded = await _attempt(reload);
              if (!reloaded) failure = RestoreFailure.reload;
            }
          }
        }
      } finally {
        resumed = await _attempt(() => resume(selectionClearAttempted: attempted,
          selectionCleared: cleared, dataReplaced: replaced, reloadSucceeded: reloaded));
      }
      failure ??= resumed ? null : RestoreFailure.resume;
      return (failure: failure, selectionClearAttempted: attempted,
        selectionCleared: cleared, dataReplaced: replaced, resumed: resumed);
    } finally {
      _active = false;
    }
  }
}

Future<bool> _attempt(Future<void> Function() operation) async {
  try {
    await operation();
    return true;
  } on DatabaseException {
    return false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  } on StateError {
    return false;
  } on ArgumentError {
    return false;
  } on FormatException {
    return false;
  }
}
