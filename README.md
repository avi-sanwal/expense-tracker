# Personal Budget & Expense Log

A local-first Flutter Android app for tracking expenses. Notification capture and analytics are optional.

## Develop

With Flutter and an Android SDK installed, run from the repository root:

```sh
flutter pub get --enforce-lockfile
flutter test
flutter analyze --no-fatal-infos
flutter run
```

To build a debug APK for local testing, run `flutter build apk --debug`. The output is `build/app/outputs/flutter-apk/app-debug.apk`. Release distribution requires a properly configured signing key.

## GitHub Actions

The Android CI workflow runs tests, Dart analysis, security checks, and a debug APK build for pull requests. Download the `expense-tracker-debug-apk` artifact from a successful workflow run; no local Android SDK is needed.

## Android integration

The active Android notification listener is in `android/app/src/main/kotlin/com/expenselog/` and is registered in `android/app/src/main/AndroidManifest.xml`. The files in `android_native_reference/` are historical examples; do not copy them over the active implementation.

## Setup and privacy

First-run setup offers spending targets and optional Android notification capture. Skip setup to use the defaults. Existing installations keep their settings.

Telemetry starts off. A build with a configured recipient offers an optional privacy switch during setup and in Settings. If enabled, the app automatically sends counts of corrections between bundled categories. Turning it off discards unsent corrections. The upgrade discards the queue created before opt-in.

Release builders can configure the HTTPS destination with `--dart-define=EXPENSE_TELEMETRY_URL=...`. The standard build supplies no destination, so it offers no upload option and collects no telemetry.
