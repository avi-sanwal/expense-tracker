import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import '../../core/db/v1_backup_snapshot.dart';
import '../../core/backup/v1_backup_files.dart';
import '../../core/logging/app_logger.dart';
import '../../modules/ai_advisor/ai_advisor_service.dart';
import '../widgets/notification_setup.dart';
import '../widgets/merchant_choices.dart';
import '../widgets/offline_model_card.dart';
import 'category_rules_screen.dart';
import 'accounts_screen.dart';
import 'categories_screen.dart';

class SettingsScreen extends StatefulWidget {
  final double monthlyLimit;
  final double yearlyLimit;
  final bool telemetryEnabled;
  final String? telemetryRecipient;
  final Future<void> Function(bool enabled)? onTelemetryChanged;
  final VoidCallback onUpdated;
  final MerchantFeaturesAvailability merchantAvailability;
  final Future<bool> Function()? onSaveBackup;

  const SettingsScreen({
    super.key,
    required this.monthlyLimit,
    required this.yearlyLimit,
    required this.onUpdated,
    this.telemetryEnabled = false,
    this.telemetryRecipient,
    this.onTelemetryChanged,
    this.merchantAvailability = const MerchantFeaturesAvailability(),
    this.onSaveBackup,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _monthlyCtrl;
  late TextEditingController _yearlyCtrl;
  final _geminiCtrl = TextEditingController();
  final _openaiCtrl = TextEditingController();
  bool _savingTelemetry = false;
  bool _savingBackup = false;

  Future<void> _saveBackup() async {
    final save = widget.onSaveBackup;
    if (save == null || _savingBackup) return;
    setState(() => _savingBackup = true);
    try {
      if (await save()) _showSettingsMessage('Backup saved.');
    } on BackupFileUnavailable {
      _backupFailed();
    } on V1BackupSnapshotRefused {
      _backupFailed();
    } on DatabaseException {
      _backupFailed();
    } on FormatException {
      _backupFailed();
    } on StateError {
      _backupFailed();
    } on ArgumentError {
      _backupFailed();
    } finally {
      if (mounted) setState(() => _savingBackup = false);
    }
  }

  void _backupFailed() {
    AppLogger.error('SettingsScreen', 'Could not save backup.');
    _showSettingsMessage('Could not save the backup. Please try again.');
  }

  String _targetText(double value) =>
      value % 1 == 0 ? value.toStringAsFixed(0) : value.toString();

  @override
  void initState() {
    super.initState();
    _monthlyCtrl = TextEditingController(text: _targetText(widget.monthlyLimit));
    _yearlyCtrl = TextEditingController(text: _targetText(widget.yearlyLimit));
  }

  @override
  void dispose() {
    _monthlyCtrl.dispose();
    _yearlyCtrl.dispose();
    _geminiCtrl.dispose();
    _openaiCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveTargets() async {
    final m = double.tryParse(_monthlyCtrl.text);
    final y = double.tryParse(_yearlyCtrl.text);
    if (m == null || !m.isFinite || m <= 0 || y == null || !y.isFinite || y <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter valid positive numbers for targets.')),
      );
      return;
    }
    try {
      await AppDatabase.instance.updateTargets(m, y);
    } on DatabaseException {
      AppLogger.error('SettingsScreen', 'Could not save targets.');
      _showSettingsMessage('Could not save targets. Please try again.');
      return;
    }
    AppLogger.info('SettingsScreen', 'Updated targets.');
    widget.onUpdated();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Targets saved locally.')));
  }

  void _showSettingsMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _changeTelemetry(bool enabled) async {
    final save = widget.onTelemetryChanged;
    if (save == null || _savingTelemetry) return;
    setState(() => _savingTelemetry = true);
    try {
      await save(enabled);
    } on DatabaseException {
      if (mounted) _showSettingsMessage('Could not save your telemetry choice. Please try again.');
    } finally {
      if (mounted) setState(() => _savingTelemetry = false);
    }
  }

  void _showLocalLogs() {
    final logs = AppLogger.entries;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('On-Device Diagnostic Logs'),
        content: SizedBox(
          width: double.maxFinite,
          height: 320,
          child: logs.isEmpty
              ? const Center(child: Text('No log entries yet.'))
              : ListView.builder(
                  itemCount: logs.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      logs[i].formatLine(),
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        color: logs[i].level == LogLevel.error
                            ? Colors.red.shade700
                            : (logs[i].level == LogLevel.warn ? Colors.amber.shade900 : Colors.black87),
                      ),
                    ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              AppLogger.clear();
              Navigator.pop(ctx);
            },
            child: const Text('Clear'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final telemetryRecipient = widget.telemetryRecipient;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.merchantAvailability.available) ...[
          MerchantChoices(availability: widget.merchantAvailability),
          const SizedBox(height: 16),
        ],
        const Text('Expense Targets', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                TextField(
                  controller: _monthlyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Monthly Limit (₹)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _yearlyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Yearly Limit (₹)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                FilledButton(onPressed: _saveTargets, child: const Text('Save Targets')),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text('Auto-Logging (Optional)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                title: const Text('Android Notification Access'),
                subtitle: const Text('Choose apps to process their notifications while Expense Log is open. No apps are selected by default.'),
                trailing: FilledButton.tonal(
                  onPressed: () => openNotificationAccessSettings(context),
                  child: const Text('Settings'),
                ),
              ),
              TextButton(
                onPressed: () => selectNotificationApps(context),
                child: const Text('Select notification apps'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (telemetryRecipient != null) ...[
          const Text('Privacy', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Card(
            child: SwitchListTile(
              title: const Text('Share category corrections'),
              subtitle: Text(
                'Send already queued counts of changes between built-in categories to $telemetryRecipient '
                'to help improve automatic categorization. This build keeps ledger corrections '
                'on this device. Turning this off clears unsent corrections.',
              ),
              value: widget.telemetryEnabled,
              onChanged: _savingTelemetry || widget.onTelemetryChanged == null
                  ? null
                  : _changeTelemetry,
            ),
          ),
          const SizedBox(height: 16),
        ],
        Card(
          child: ListTile(
            title: const Text('Accounts'),
            subtitle: const Text('View and add accounts and payment cards.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const AccountsScreen()),
            ),
          ),
        ),
        const OfflineModelCard(),
        Card(
          child: ListTile(
            title: const Text('Categories'),
            subtitle: const Text('Manage categories on this device.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => CategoriesScreen(onChanged: widget.onUpdated)),
            ),
          ),
        ),
        Card(
          child: ListTile(
            title: const Text('Category rules'),
            subtitle: const Text('Manage approved rules on this device.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const CategoryRulesScreen()),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: ExpansionTile(
            title: const Text('AI spending advice'),
            subtitle: const Text('Optional. Requires a provider key.'),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            children: [
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => AiAdvisorService.openKeySetupPage(AiProvider.gemini),
                        child: const Text('Get Gemini Key'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => AiAdvisorService.openKeySetupPage(AiProvider.openai),
                        child: const Text('Get OpenAI Key'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _geminiCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Paste Gemini API Key (Optional)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  onPressed: () async {
                    if (_geminiCtrl.text.trim().isEmpty) return;
                    await AiAdvisorService.saveApiKey(AiProvider.gemini, _geminiCtrl.text);
                    _geminiCtrl.clear();
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Gemini key saved in device Keystore.')),
                    );
                  },
                  child: const Text('Save Gemini Key'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _openaiCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Paste OpenAI API Key (Optional)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  onPressed: () async {
                    if (_openaiCtrl.text.trim().isEmpty) return;
                    await AiAdvisorService.saveApiKey(AiProvider.openai, _openaiCtrl.text);
                    _openaiCtrl.clear();
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('OpenAI key saved in device Keystore.')),
                    );
                  },
                  child: const Text('Save OpenAI Key'),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text('Backup & Diagnostics', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Local backup', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(widget.onSaveBackup == null
                    ? 'Backup and restore are unavailable while support for the new ledger is being prepared.'
                    : 'Backup files are not encrypted. Choose a safe place to save them. Restore is available during setup.'),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: widget.onSaveBackup == null || _savingBackup ? null : _saveBackup,
                  icon: const Icon(Icons.download),
                  label: _savingBackup
                      ? Semantics(liveRegion: true, child: const Text('Saving backup file...'))
                      : const Text('Save backup file'),
                ),
                const Divider(height: 24),
                OutlinedButton.icon(
                  onPressed: _showLocalLogs,
                  icon: const Icon(Icons.bug_report_outlined),
                  label: const Text('View On-Device Diagnostic Logs'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
