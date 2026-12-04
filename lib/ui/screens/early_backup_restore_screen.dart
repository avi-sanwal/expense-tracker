import 'package:flutter/material.dart';

import '../../core/backup/restore_coordinator.dart';
import '../../core/backup/v1_backup_files.dart';
import '../../models/v1_backup.dart';
import '../../models/v1_backup_preflight.dart';
import '../../modules/categories/built_in_category_catalog.dart';

class EarlyBackupRestoreScreen extends StatefulWidget {
  const EarlyBackupRestoreScreen({super.key, required this.catalog,
    required this.chooseBackup, required this.coordinator});

  final BuiltInCategoryCatalog catalog;
  final Future<V1Backup?> Function() chooseBackup;
  final RestoreCoordinator coordinator;

  @override
  State<EarlyBackupRestoreScreen> createState() => _EarlyBackupRestoreScreenState();
}

class _EarlyBackupRestoreScreenState extends State<EarlyBackupRestoreScreen> {
  V1Backup? _preview;
  String? _progress;
  bool get _busy => _progress != null;
  String? _message;

  Future<void> _choose() async {
    setState(() { _progress = 'Reading backup...'; _preview = null; _message = null; });
    try {
      final backup = await widget.chooseBackup();
      if (backup != null) validateV1BackupForRestore(backup, widget.catalog);
      if (mounted) setState(() => _preview = backup);
    } on FormatException {
      if (mounted) setState(() => _message = 'This backup is invalid or unsupported.');
    } on BackupFileUnavailable {
      if (mounted) setState(() => _message = 'Could not read the backup. Please try again.');
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  Future<void> _restore() async {
    final backup = _preview;
    if (backup == null || _busy) return;
    setState(() { _progress = 'Restoring backup...'; _message = null; });
    final result = await widget.coordinator.restore(backup);
    if (!mounted) return;
    if (result.dataReplaced && result.failure == null && result.resumed) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _progress = null;
      if (result.dataReplaced) {
        _preview = null;
        _message = 'Backup restored, but the app could not refresh. Restart the app and check notification settings.';
      } else if (result.selectionCleared) {
        _message = 'Restore failed. Your data was not replaced. The notification app selection was cleared; choose apps again if needed.';
      } else if (result.selectionClearAttempted) {
        _message = 'Could not clear the notification app selection. Your data was not replaced. The selection may have changed; choose apps again if needed.';
      } else {
        _message = 'Could not restore the backup. Your data was not replaced. Please try again.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Restore from backup')),
        body: SafeArea(child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Backup files are not encrypted. Choose a file you trust.'),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _busy ? null : _choose,
              child: const Text('Choose backup to restore')),
            if (preview != null) ...[
              const SizedBox(height: 16),
              const Text('Restore preview', style: TextStyle(fontWeight: FontWeight.bold)),
              Text('${preview.entries.length} transactions, ${preview.accounts.length} accounts, ${preview.categories.length} categories'),
              const Text('Restoring replaces the current local ledger and targets. Notification app selection and sharing choices will be cleared. Android system access may remain enabled.'),
              const Text('The app selection is cleared first. If restore fails, your existing data remains, but you may need to choose apps again.'),
              const SizedBox(height: 12),
              FilledButton(onPressed: _busy ? null : _restore,
                child: const Text('Restore and replace')),
              TextButton(onPressed: _busy ? null : () => setState(() => _preview = null),
                child: const Text('Cancel restore')),
            ],
            if (_message case final message?)
              Semantics(liveRegion: true, child: Text(message)),
            if (_progress case final progress?)
              Semantics(liveRegion: true, child: Column(children: [
                const ExcludeSemantics(child: CircularProgressIndicator()),
                Text(progress),
              ])),
          ]),
        )),
      ),
    );
  }
}
