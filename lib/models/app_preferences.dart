enum SetupStep { welcome, notifications, targets, options }

class AppPreferences {
  final bool setupCompleted;
  final bool telemetryEnabled;
  final SetupStep setupStep;

  const AppPreferences({
    required this.setupCompleted,
    required this.telemetryEnabled,
    this.setupStep = SetupStep.welcome,
  });
}
