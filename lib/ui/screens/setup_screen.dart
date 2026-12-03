import 'package:flutter/material.dart';

import '../../modules/ai_advisor/offline_model_service.dart';
import '../widgets/notification_setup.dart';
import '../widgets/offline_model_card.dart';

typedef SetupCompletion = Future<void> Function({
  required double monthlyLimit,
  required double yearlyLimit,
  required bool telemetryEnabled,
});

class SetupScreen extends StatefulWidget {
  const SetupScreen({
    super.key,
    required this.monthlyLimit,
    required this.yearlyLimit,
    required this.telemetryRecipient,
    required this.onFinish,
    this.offlineModel,
  });

  final double monthlyLimit;
  final double yearlyLimit;
  final String? telemetryRecipient;
  final SetupCompletion onFinish;
  final OfflineModelService? offlineModel;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _budgetForm = GlobalKey<FormState>();
  late final _monthly = TextEditingController(text: _limitText(widget.monthlyLimit));
  late final _yearly = TextEditingController(text: _limitText(widget.yearlyLimit));
  bool _showOptions = false;
  bool _telemetryEnabled = false;
  bool _saving = false;
  bool _saveFailed = false;

  String _limitText(double limit) => limit % 1 == 0 ? limit.toStringAsFixed(0) : limit.toString();

  @override
  void dispose() {
    _monthly.dispose();
    _yearly.dispose();
    super.dispose();
  }

  String? _validateLimit(String? input) {
    final limit = double.tryParse(input?.trim() ?? '');
    return limit == null || !limit.isFinite || limit <= 0
        ? 'Enter a valid limit greater than zero.'
        : null;
  }

  void _continue() {
    if (!_budgetForm.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saveFailed = false;
      _showOptions = true;
    });
  }

  Future<void> _finish({required bool useExistingLimits}) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await widget.onFinish(
        monthlyLimit: useExistingLimits ? widget.monthlyLimit : double.parse(_monthly.text.trim()),
        yearlyLimit: useExistingLimits ? widget.yearlyLimit : double.parse(_yearly.text.trim()),
        telemetryEnabled: !useExistingLimits && widget.telemetryRecipient != null && _telemetryEnabled,
      );
    } on Exception {
      if (!mounted) return;
      setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _limitField(TextEditingController controller, String label) => TextFormField(
    controller: controller,
    enabled: !_saving,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
    validator: _validateLimit,
  );

  Widget _budgetFields() => Form(
    key: _budgetForm,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Set the spending targets shown on your dashboard. You can change them later.'),
        const SizedBox(height: 20),
        _limitField(_monthly, 'Monthly limit (\u20b9)'),
        const SizedBox(height: 12),
        _limitField(_yearly, 'Yearly limit (\u20b9)'),
      ],
    ),
  );

  Widget _options(BuildContext context) {
    final theme = Theme.of(context);
    final recipient = widget.telemetryRecipient;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Automatic expense logging', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        const Text(
          'Optional. Choose the apps whose notifications to read, then grant '
          'notification access in Android settings. You can always log expenses manually.',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              onPressed: _saving ? null : () => selectNotificationApps(context),
              child: const Text('Select notification apps'),
            ),
            TextButton(
              onPressed: _saving ? null : () => openNotificationAccessSettings(context),
              child: const Text('Open Android settings'),
            ),
          ],
        ),
        if (recipient != null) ...[
          const SizedBox(height: 12),
          const Divider(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Share category corrections'),
            subtitle: Text(
              'Send already queued counts of changes between built-in categories to $recipient '
              'to help improve automatic categorization. This build keeps ledger corrections '
              'and transaction details on this device.',
            ),
            value: _telemetryEnabled,
            onChanged: _saving ? null : (value) => setState(() => _telemetryEnabled = value),
          ),
        ],
        const SizedBox(height: 12),
        OfflineModelCard(model: widget.offlineModel, interactive: !_saving),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('Set up Expense Log')),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Step ${_showOptions ? 2 : 1} of 2', style: theme.textTheme.labelMedium),
                    const SizedBox(height: 8),
                    Semantics(
                      header: true,
                      liveRegion: true,
                      child: Text(
                        _showOptions ? 'Choose optional features' : 'Set spending targets',
                        style: theme.textTheme.headlineSmall,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_showOptions) _options(context) else _budgetFields(),
                    if (_saveFailed) ...[
                      const SizedBox(height: 12),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          'Could not save setup. Please try again.',
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _saving ? null : _showOptions
                          ? () => _finish(useExistingLimits: false)
                          : _continue,
                      child: Text(_saving ? 'Saving...' : _showOptions ? 'Finish setup' : 'Continue'),
                    ),
                    TextButton(
                      onPressed: _saving ? null : _showOptions
                          ? () => setState(() {
                              _saveFailed = false;
                              _showOptions = false;
                            })
                          : () => _finish(useExistingLimits: true),
                      child: Text(_showOptions ? 'Back' : 'Skip setup'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
