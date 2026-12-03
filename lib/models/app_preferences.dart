enum SetupStep { welcome, notifications, assistance, accounts, statement, targets, options }
enum AssistanceChoice { onDevice, cloud, none }

class AppPreferences {
  final bool setupCompleted;
  final bool telemetryEnabled;
  final SetupStep setupStep;
  final AssistanceChoice? assistanceChoice;

  const AppPreferences({
    required this.setupCompleted,
    required this.telemetryEnabled,
    this.setupStep = SetupStep.welcome,
    this.assistanceChoice,
  });
}
