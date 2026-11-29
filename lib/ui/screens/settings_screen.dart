import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../modules/ai_advisor/ai_advisor_service.dart';
import '../../modules/analytics/analytics_service.dart';
import '../../modules/ingestion/alert_parser.dart';

class SettingsScreen extends StatefulWidget {
  final double monthlyLimit;
  final double yearlyLimit;
  final int analyticsQueueCount;
  final VoidCallback onUpdated;

  const SettingsScreen({
    super.key,
    required this.monthlyLimit,
    required this.yearlyLimit,
    required this.analyticsQueueCount,
    required this.onUpdated,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _monthlyCtrl;
  late TextEditingController _yearlyCtrl;
  final _geminiCtrl = TextEditingController();
  final _openaiCtrl = TextEditingController();
  final _analyticsUrlCtrl = TextEditingController();
  bool _syncingAnalytics = false;

  @override
  void initState() {
    super.initState();
    _monthlyCtrl = TextEditingController(text: widget.monthlyLimit.toStringAsFixed(0));
    _yearlyCtrl = TextEditingController(text: widget.yearlyLimit.toStringAsFixed(0));
  }

  @override
  void dispose() {
    _monthlyCtrl.dispose();
    _yearlyCtrl.dispose();
    _geminiCtrl.dispose();
    _openaiCtrl.dispose();
    _analyticsUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveTargets() async {
    final m = double.tryParse(_monthlyCtrl.text);
    final y = double.tryParse(_yearlyCtrl.text);
    if (m == null || m <= 0 || y == null || y <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter valid positive numbers for targets.')),
      );
      return;
    }
    await AppDatabase.instance.updateTargets(m, y);
    AppLogger.info('SettingsScreen', 'Updated targets (monthly: $m, yearly: $y)');
    widget.onUpdated();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Targets saved locally.')));
  }

  Future<void> _exportBackup() async {
    final json = await AppDatabase.instance.exportAsJson();
    await Clipboard.setData(ClipboardData(text: json));
    AppLogger.info('SettingsScreen', 'Exported JSON backup to clipboard');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Full local JSON backup copied to clipboard.')),
    );
  }

  Future<void> _selectNotificationApps() async {
    try {
      final apps = await AlertParser.getNotificationApps();
      if (!mounted) return;
      final selected = {for (final app in apps) if (app.selected) app.packageName};
      final result = await showDialog<Set<String>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Select notification apps'),
            content: SizedBox(
              width: double.maxFinite,
              child: apps.isEmpty
                  ? const Text('No launchable apps were found.')
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        const Text('Only launchable apps are listed. Select the apps whose notifications you want to process.'),
                        for (final app in apps)
                          CheckboxListTile(
                            title: Text(app.label),
                            subtitle: Text(app.packageName),
                            value: selected.contains(app.packageName),
                            onChanged: (value) => setDialogState(() {
                              if (value == true) {
                                selected.add(app.packageName);
                              } else {
                                selected.remove(app.packageName);
                              }
                            }),
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, selected), child: const Text('Save')),
            ],
          ),
        ),
      );
      if (result == null) return;
      await AlertParser.setNotificationApps(result);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Notification app selection saved.')),
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message ?? 'Could not configure notification apps.')),
      );
    } on MissingPluginException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Notification app selection is available on Android.')),
      );
    }
  }

  Future<void> _syncAnalytics() async {
    setState(() => _syncingAnalytics = true);
    try {
      final events = await AppDatabase.instance.getQueuedAnalytics();
      final legacyEvents = events.where((event) => event.transactionId == null).toList();
      if (!mounted) return;
      var approvedLegacyIds = <int>{};
      if (legacyEvents.isNotEmpty) {
        if (legacyEvents.any((event) => event.id == null)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('An older correction cannot be synced because its ID is missing.')),
          );
          return;
        }
        final sendAll = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Older corrections may be outdated'),
            content: Text(
              '${legacyEvents.length} older corrections could not be linked to a transaction '
              'and may no longer match your records. Choose whether to send them.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Send current only')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Send all')),
            ],
          ),
        );
        if (!mounted || sendAll == null) return;
        if (sendAll) approvedLegacyIds = legacyEvents.map((event) => event.id!).toSet();
      }
      final message = await AnalyticsService.flushCorrections(
        _analyticsUrlCtrl.text,
        approvedLegacyIds: approvedLegacyIds,
      );
      if (!mounted) return;
      widget.onUpdated();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } on DatabaseException {
      _showAnalyticsSyncError();
    } on PlatformException {
      _showAnalyticsSyncError();
    } finally {
      if (mounted) setState(() => _syncingAnalytics = false);
    }
  }

  void _showAnalyticsSyncError() {
    AppLogger.error('SettingsScreen', 'Could not sync analytics');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not sync analytics. Please try again.')),
    );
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
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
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
                  onPressed: () async {
                    final err = await AlertParser.openNotificationSettings();
                    if (err != null && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
                    }
                  },
                  child: const Text('Settings'),
                ),
              ),
              TextButton(
                onPressed: _selectNotificationApps,
                child: const Text('Select notification apps'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text('Connect AI (Optional BYOK)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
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
        ),
        const SizedBox(height: 16),
        const Text('Analytics, Backup & Diagnostics', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _analyticsUrlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Analytics Endpoint URL',
                    hintText: 'https://your-analytics-server.com/events',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  onPressed: _syncingAnalytics ? null : _syncAnalytics,
                  child: Text('Sync Anonymised Analytics (${widget.analyticsQueueCount} queued)'),
                ),
                const Divider(height: 24),
                OutlinedButton.icon(
                  onPressed: _exportBackup,
                  icon: const Icon(Icons.download),
                  label: const Text('Copy Local JSON Backup'),
                ),
                const SizedBox(height: 8),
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
