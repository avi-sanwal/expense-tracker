enum SetupStep { welcome, notifications, assistance, accounts, statement, targets, options }
enum AssistanceChoice { onDevice, cloud, none }
enum MerchantChoice { allow, skip }

class AppPreferences {
  final bool setupCompleted;
  final bool telemetryEnabled;
  final SetupStep setupStep;
  final AssistanceChoice? assistanceChoice;
  final MerchantChoice? merchantLookupChoice;
  final MerchantChoice? merchantShareChoice;

  const AppPreferences({
    required this.setupCompleted,
    required this.telemetryEnabled,
    this.setupStep = SetupStep.welcome,
    this.assistanceChoice,
    this.merchantLookupChoice,
    this.merchantShareChoice,
  });
}
