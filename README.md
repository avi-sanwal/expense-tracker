# Personal Budget & Expense Log

A local-first Flutter Android app for tracking expenses. Notification capture and analytics are optional.

## Offline spending advisor and category rules

Enable **Offline AI** during first-run setup or in Settings to download the 533 MB Qwen3.5-0.8B Q4_K_M model. After the download, **Get offline tips** in Reports uses the selected monthly report on the device. Disabling Offline AI stops model use and keeps the verified download available for re-enabling. [Qwen model and Apache 2.0 license](https://huggingface.co/Qwen/Qwen3.5-0.8B) · [Quantized model file](https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF)

For a transaction that needs category review, use **Generate rule for future matches** and review the proposed merchant phrase and category before saving. Open **Category rules** in Settings to see the prebuilt rules, verify a model-generated rule as user-owned, or add a user-owned rule manually.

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

## Android releases

The release workflow runs Android CI on the tagged commit, then builds a signed APK and creates a draft GitHub Release with the APK and its SHA-256 checksum. It also creates a GitHub build provenance attestation for the signed APK. The tag must match the version name in `pubspec.yaml` and point to a commit in the history of `main`. Review the draft before publishing it.

The `release` GitHub environment contains the secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, and `ANDROID_KEY_ALIAS`, and the variable `ANDROID_CERT_SHA256` containing the lowercase certificate SHA-256 digest without colons. The environment permits version tags and requires approval by the repository owner. A ruleset restricts version tag creation, updates, and deletion to administrators. The release job can access the private key, so only trusted commits should be tagged. The operational signing key is stored in the GitHub environment, with the keystore and password backed up in 1Password. The same signing key is needed for app updates.

To release, update the version name and increment the Android build number in `pubspec.yaml`, merge the change to `main`, and push a matching tag such as `v1.0.0`. Approve the release environment job, then check the workflow and draft release before publishing. If a draft already exists, resolve it before retrying the workflow.

To verify a downloaded APK, compare its checksum with `SHA256SUMS.txt`, inspect its signing certificate with Android SDK `apksigner verify --print-certs`, and compare its SHA-256 digest with the independently recorded certificate fingerprint. Verify GitHub provenance with `gh attestation verify expense-tracker-release.apk -R OWNER/REPOSITORY`. A checksum alone does not establish the publisher's identity, and provenance does not establish that the source is safe.

The release signing certificate SHA-256 fingerprint is:

```text
c83c76e7801c633657678884e5227fa1884009a1115ce7fe3ee87e88682120a1
```

## Android integration

The active Android notification listener is in `android/app/src/main/kotlin/com/expenselog/` and is registered in `android/app/src/main/AndroidManifest.xml`. The files in `android_native_reference/` are historical examples; do not copy them over the active implementation.

## Setup and privacy

First-run setup offers spending targets and optional Android notification capture. Skip setup to use the defaults. This build opens a fresh local ledger. If you update from the original v1.0.0 release, you will go through first-run setup again. The original database remains separate.

Telemetry starts off. A build with a configured recipient offers an optional privacy switch during setup and in Settings. If enabled, the app may send already queued counts of corrections between bundled categories to that recipient. This build keeps ledger corrections on this device. Turning the switch off discards unsent corrections.

Release builders can configure the HTTPS destination with `--dart-define=EXPENSE_TELEMETRY_URL=...`. The standard build supplies no destination, so it offers no upload option and collects no telemetry.
