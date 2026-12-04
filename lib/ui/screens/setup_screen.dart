import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/logging/app_logger.dart';
import '../../models/app_preferences.dart';
import '../../modules/ai_advisor/offline_model_service.dart';
import '../../modules/ingestion/alert_parser.dart';
import '../widgets/notification_setup.dart';
import '../widgets/merchant_choices.dart';
import '../widgets/offline_model_card.dart';
import 'accounts_screen.dart';
import 'import_screen.dart';

typedef SetupCompletion = Future<void> Function({
  required double monthlyLimit,
  required double yearlyLimit,
  required bool telemetryEnabled,
});
typedef SetupProgress = Future<void> Function({
  required SetupStep step, double? monthlyLimit, double? yearlyLimit,
  AssistanceChoice? assistanceChoice,
  required bool saveAssistanceChoice,
});

class SetupScreen extends StatefulWidget {
  const SetupScreen({
    super.key,
    required this.monthlyLimit,
    required this.yearlyLimit,
    required this.telemetryRecipient,
    required this.onFinish,
    this.onFinishAndReview,
    this.hasReviewItems,
    this.onRestoreBackup,
    this.restoreBusy = false,
    required this.onProgress,
    this.initialStep = SetupStep.welcome,
    this.initialAssistanceChoice,
    this.offlineModel,
    this.merchantAvailability = const MerchantFeaturesAvailability(),
  });

  final double monthlyLimit;
  final double yearlyLimit;
  final String? telemetryRecipient;
  final SetupCompletion onFinish;
  final SetupCompletion? onFinishAndReview;
  final Future<bool> Function()? hasReviewItems;
  final Future<void> Function()? onRestoreBackup;
  final bool restoreBusy;
  final SetupProgress onProgress;
  final SetupStep initialStep;
  final AssistanceChoice? initialAssistanceChoice;
  final OfflineModelService? offlineModel;
  final MerchantFeaturesAvailability merchantAvailability;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> with WidgetsBindingObserver {
  final _budgetForm = GlobalKey<FormState>();
  late final _monthly = TextEditingController(text: _limitText(widget.monthlyLimit));
  late final _yearly = TextEditingController(text: _limitText(widget.yearlyLimit));
  late SetupStep _step = widget.initialStep;
  late AssistanceChoice? _assistanceChoice = widget.initialAssistanceChoice;
  late double _savedMonthly = widget.monthlyLimit;
  late double _savedYearly = widget.yearlyLimit;
  bool _telemetryEnabled = false;
  bool _saving = false;
  bool _saveFailed = false;
  bool _reviewAvailable = false;
  bool _checkingReview = false;
  bool _reviewCheckFailed = false;
  int _reviewGeneration = 0;
  bool _disablePending = false;
  bool? _notificationAccess;
  List<String>? _selectedApps;
  bool _statusLoading = true;
  bool _hasNotificationStatus = false;
  int _statusGeneration = 0;

  String _limitText(double limit) => limit % 1 == 0 ? limit.toStringAsFixed(0) : limit.toString();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_step == SetupStep.notifications) _refreshNotificationStatus();
    if (_step == SetupStep.options) unawaited(_refreshReviewAvailability());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _step == SetupStep.notifications) {
      _refreshNotificationStatus();
    }
    if (state == AppLifecycleState.resumed && _step == SetupStep.options) {
      unawaited(_refreshReviewAvailability());
    }
  }

  @override
  void dispose() {
    _reviewGeneration++;
    _statusGeneration++;
    WidgetsBinding.instance.removeObserver(this);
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

  Future<void> _move(SetupStep next, {bool saveTargets = false}) async {
    if (_saving) return;
    if (saveTargets && !_budgetForm.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final monthly = saveTargets ? double.parse(_monthly.text.trim()) : null;
    final yearly = saveTargets ? double.parse(_yearly.text.trim()) : null;
    setState(() { _saving = true; _saveFailed = false; });
    try {
      if (_step == SetupStep.assistance && next == SetupStep.accounts &&
          _assistanceChoice != AssistanceChoice.onDevice) await _reconcileOptOut();
      await widget.onProgress(step: next, monthlyLimit: monthly, yearlyLimit: yearly,
          assistanceChoice: _step == SetupStep.assistance ? _assistanceChoice : null,
          saveAssistanceChoice: _step == SetupStep.assistance && next == SetupStep.accounts);
      if (!mounted) return;
      setState(() {
        _step = next;
        _reviewAvailable = false;
        if (monthly != null && yearly != null) {
          _savedMonthly = monthly;
          _savedYearly = yearly;
        }
      });
      if (next == SetupStep.notifications) {
        _refreshNotificationStatus();
      } else {
        _statusGeneration++;
      }
      if (next == SetupStep.options) {
        unawaited(_refreshReviewAvailability());
      } else {
        _reviewGeneration++;
      }
    } on DatabaseException {
      _showSaveFailure('Could not save setup progress');
    } on StateError {
      _showSaveFailure('Could not save setup progress');
    } on ArgumentError {
      _showSaveFailure('Could not save setup progress');
    } on OfflineModelException {
      _showSaveFailure('Could not save setup progress');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _refreshNotificationStatus() async {
    final generation = ++_statusGeneration;
    if (!_hasNotificationStatus) setState(() => _statusLoading = true);
    bool? access;
    List<String>? labels;
    try {
      access = await AlertParser.hasNotificationAccess();
    } on PlatformException {
      AppLogger.error('SetupScreen', 'Could not check notification access');
    } on MissingPluginException {
      AppLogger.error('SetupScreen', 'Notification access status unavailable');
    }
    try {
      labels = await AlertParser.getSelectedNotificationAppLabels();
    } on PlatformException {
      AppLogger.error('SetupScreen', 'Could not load notification apps');
    } on MissingPluginException {
      AppLogger.error('SetupScreen', 'Notification app selection unavailable');
    }
    if (!mounted || generation != _statusGeneration || _step != SetupStep.notifications) return;
    setState(() {
      _notificationAccess = access;
      _selectedApps = labels;
      _statusLoading = false;
      _hasNotificationStatus = true;
    });
  }

  Future<void> _chooseNotificationApps() async {
    await selectNotificationApps(context);
    if (mounted && _step == SetupStep.notifications) _refreshNotificationStatus();
  }

  Future<void> _finish({required bool useExistingLimits, bool review = false}) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      if (useExistingLimits && _assistanceChoice != AssistanceChoice.onDevice) {
        await _reconcileOptOut();
      }
      final finish = review ? widget.onFinishAndReview : widget.onFinish;
      if (finish == null) throw StateError('Review is unavailable.');
      await finish(
        monthlyLimit: _savedMonthly,
        yearlyLimit: _savedYearly,
        telemetryEnabled: !useExistingLimits && widget.telemetryRecipient != null && _telemetryEnabled,
      );
    } on DatabaseException {
      _showSaveFailure('Could not finish setup');
    } on StateError {
      _showSaveFailure('Could not finish setup');
    } on ArgumentError {
      _showSaveFailure('Could not finish setup');
    } on OfflineModelException {
      _showSaveFailure('Could not finish setup');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _refreshReviewAvailability() async {
    final check = widget.hasReviewItems;
    final generation = ++_reviewGeneration;
    if (check == null) return;
    setState(() {
      _checkingReview = true;
      _reviewCheckFailed = false;
      _reviewAvailable = false;
    });
    try {
      final available = await check();
      if (mounted && generation == _reviewGeneration) setState(() {
        _checkingReview = false;
        _reviewAvailable = available;
      });
    } on DatabaseException {
      _reviewCheckError(generation);
    } on StateError {
      _reviewCheckError(generation);
    } on ArgumentError {
      _reviewCheckError(generation);
    }
  }

  void _reviewCheckError(int generation) {
    AppLogger.error('SetupScreen', 'Could not check review availability');
    if (mounted && generation == _reviewGeneration) setState(() {
      _checkingReview = false;
      _reviewAvailable = false;
      _reviewCheckFailed = true;
    });
  }

  Future<void> _reconcileOptOut() async {
    final model = widget.offlineModel ?? OfflineModelService.instance;
    if (!model.enabled && !model.enabling && !_disablePending) return;
    _disablePending = true;
    await model.disable();
    _disablePending = false;
  }

  void _showSaveFailure(String message) {
    AppLogger.error('SetupScreen', message);
    if (mounted) setState(() => _saveFailed = true);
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
    final recipient = widget.telemetryRecipient;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
      ],
    );
  }

  Widget _assistance() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (choice, label) in [
        (AssistanceChoice.onDevice, 'On-device Qwen'),
        (AssistanceChoice.cloud, 'Cloud'),
        (AssistanceChoice.none, 'None'),
      ])
        RadioListTile<AssistanceChoice>(
          title: Text(label), value: choice, groupValue: _assistanceChoice,
          onChanged: _saving ? null : (value) => setState(() => _assistanceChoice = value),
        ),
      if (_assistanceChoice == AssistanceChoice.onDevice)
        OfflineModelCard(model: widget.offlineModel, interactive: !_saving),
      if (_assistanceChoice == AssistanceChoice.cloud)
        const Text('You can configure cloud provider keys in Settings. Aggregate preview before sharing is planned for a later update.'),
      if (widget.merchantAvailability.available) ...[
        const Divider(),
        MerchantChoices(availability: widget.merchantAvailability),
      ],
    ],
  );

  Widget _notifications() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('Optional. Android notification access applies broadly. The app processes only notifications from apps you select. This does not read SMS history. You can enter expenses manually.'),
      Semantics(
        liveRegion: true,
        child: _statusLoading
            ? const Text('Checking notification status...')
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Notification access: ${_notificationAccess == null ? 'Unavailable' : _notificationAccess! ? 'Granted' : 'Not granted'}'),
                  Text('Selected apps: ${_selectedApps == null ? 'Unavailable' : _selectedApps!.isEmpty ? 'None' : _selectedApps!.join(', ')}'),
                ],
              ),
      ),
      const Text('Notifications can be processed after setup if access is granted and apps are selected.'),
      OutlinedButton(
        onPressed: _saving ? null : _chooseNotificationApps,
        child: const Text('Select notification apps'),
      ),
      TextButton(
        onPressed: _saving ? null : () => openNotificationAccessSettings(context),
        child: const Text('Open Android settings'),
      ),
    ],
  );

  Widget _accounts() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('Accounts are optional and stay on this device. You can add them now or later in Settings.'),
      OutlinedButton(
        onPressed: _saving ? null : () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const AccountsScreen()),
        ),
        child: const Text('Manage accounts'),
      ),
    ],
  );

  Widget _statement() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('Optionally import a statement from this device. You can preview transactions before importing and review them in Recent Activity after setup.'),
      OutlinedButton(
        onPressed: _saving ? null : () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('Import statement')),
            body: ImportScreen(onImported: () {}),
          )),
        ),
        child: const Text('Choose statement'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_saving && !widget.restoreBusy,
      child: AbsorbPointer(
        absorbing: widget.restoreBusy,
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
                    Text('Step ${_step.index + 1} of 7', style: theme.textTheme.labelMedium),
                    const SizedBox(height: 8),
                    Semantics(
                      header: true,
                      liveRegion: true,
                      child: Text(
                        switch (_step) {
                          SetupStep.welcome => 'Welcome to Expense Log',
                          SetupStep.notifications => 'Notification access',
                          SetupStep.assistance => 'Choose assistance',
                          SetupStep.accounts => 'Set up accounts',
                          SetupStep.statement => 'Import a statement',
                          SetupStep.targets => 'Set spending targets',
                          SetupStep.options => 'Choose optional features',
                        },
                        style: theme.textTheme.headlineSmall,
                      ),
                    ),
                    const SizedBox(height: 16),
                    switch (_step) {
                      SetupStep.welcome => const Text('Your transactions and account details stay on this device. You can record expenses manually without granting access.'),
                      SetupStep.notifications => _notifications(),
                      SetupStep.assistance => _assistance(),
                      SetupStep.accounts => _accounts(),
                      SetupStep.statement => _statement(),
                      SetupStep.targets => _budgetFields(),
                      SetupStep.options => _options(context),
                    },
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
                    if (_step == SetupStep.welcome)
                      OutlinedButton(
                        onPressed: _saving || widget.onRestoreBackup == null
                            ? null : widget.onRestoreBackup,
                        child: const Text('Restore from backup'),
                      ),
                    FilledButton(
                      onPressed: _saving ? null : switch (_step) {
                        SetupStep.welcome => () => _move(SetupStep.notifications),
                        SetupStep.notifications => () => _move(SetupStep.assistance),
                        SetupStep.assistance => _assistanceChoice == null ? null : () => _move(SetupStep.accounts),
                        SetupStep.accounts => () => _move(SetupStep.statement),
                        SetupStep.statement => () => _move(SetupStep.targets),
                        SetupStep.targets => () => _move(SetupStep.options, saveTargets: true),
                        SetupStep.options => () => _finish(useExistingLimits: false),
                      },
                      child: Text(_saving ? 'Saving...' : switch (_step) {
                        SetupStep.options => 'Finish setup',
                        _ => 'Continue',
                      }),
                    ),
                    if (_step == SetupStep.assistance)
                      TextButton(
                        onPressed: _saving ? null : () {
                          setState(() => _assistanceChoice = null);
                          _move(SetupStep.accounts);
                        },
                        child: const Text('Skip assistance'),
                      ),
                    if (_step == SetupStep.accounts)
                      TextButton(
                        onPressed: _saving ? null : () => _move(SetupStep.statement),
                        child: const Text('Skip accounts'),
                      ),
                    if (_step == SetupStep.statement)
                      TextButton(
                        onPressed: _saving ? null : () => _move(SetupStep.targets),
                        child: const Text('Skip statement'),
                      ),
                    TextButton(
                      onPressed: _saving ? null : () => _finish(useExistingLimits: true),
                      child: const Text('Skip setup'),
                    ),
                    if (_step == SetupStep.options && widget.hasReviewItems != null)
                      Semantics(
                        container: true,
                        liveRegion: true,
                        label: _checkingReview
                            ? 'Checking for entries to review...'
                            : _reviewCheckFailed
                                ? 'Could not check Review. You can review entries later.'
                                : _reviewAvailable
                                    ? 'Entries are ready to review.'
                                    : 'No entries need review.',
                        child: _checkingReview || _reviewCheckFailed
                            ? ExcludeSemantics(child: Text(_checkingReview
                                ? 'Checking for entries to review...'
                                : 'Could not check Review. You can review entries later.'))
                            : const SizedBox(width: 1, height: 1),
                      ),
                    if (_step == SetupStep.options && _reviewAvailable && widget.onFinishAndReview != null)
                      OutlinedButton(
                        onPressed: _saving ? null : () => _finish(useExistingLimits: false, review: true),
                        child: const Text('Finish and review'),
                      ),
                    if (_step != SetupStep.welcome)
                      TextButton(
                        onPressed: _saving ? null : () => _move(SetupStep.values[_step.index - 1]),
                        child: const Text('Back'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        ),
      ),
    );
  }
}
