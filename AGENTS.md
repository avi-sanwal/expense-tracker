# Repository Guidelines

## Project Structure

This is a local-first Flutter Android expense tracker. `lib/main.dart` starts the app; `lib/core/` contains database and logging code; `lib/models/` contains models; `lib/modules/` contains feature logic; and `lib/ui/` contains screens and widgets. Rules live in `assets/rules/`, Android platform code in `android/app/src/main/`, and tests in `test/`. `android_native_reference/` contains reference Kotlin files.

## Development Commands

Run from the repository root with Flutter and the Android SDK installed:

- `flutter pub get` resolves dependencies.
- `flutter run` starts the app on a device or emulator.
- `flutter test` runs the test suite; `flutter test test/app_logic_test.dart` runs one file.
- `flutter analyze` performs static analysis.
- `dart format lib test` formats Dart code.
- `flutter build apk --debug` builds an Android APK for local testing.

## Architecture and Code Style

For new work, follow [Flutter's architecture recommendations](https://docs.flutter.dev/app-architecture/recommendations): separate UI, application logic, and data access; keep business logic out of widgets; and make dependencies explicit. Prefer immutable models and small, focused interfaces. Improve existing boundaries incrementally when a change needs them; avoid unrelated rewrites.

Follow [Effective Dart](https://dart.dev/effective-dart): format with `dart format`, use `snake_case` for files, `UpperCamelCase` for types, and `lowerCamelCase` for members. Use null safety, explicit error handling, and descriptive names. The project depends on `flutter_lints`; add an analysis configuration when adopting its recommended rules rather than assuming they are already enabled.

## UI Design

Use Material 3 components and the app theme. Keep frequent tasks quick and make financial totals easy to understand and correct.

- Keep routine tasks quick. Give frequent actions a clear path and keep day-to-day tracking usable offline. Make automation and category learning optional.
- Explain what users see. Label reporting periods and totals, show what is excluded, and put errors beside the affected input. Show uncertain matches in the review queue and keep unresolved duplicates out of totals.
- Match safeguards to the consequences. Preview parsed alerts, statement imports, and backup restores. Explain what will be saved, skipped, or replaced. Make edits easy to correct and offer undo where supported.
- Use accessible, consistent controls. Pair color signals with text and keep labels and actions legible on narrow screens and at larger text sizes.

Evaluate significant UI changes with realistic user tasks. Check whether users can complete the task, understand the result, and recover from mistakes.

## Testing

Add focused tests for behavior changes and bug fixes. Use `flutter_test`, descriptive test names, and `*_test.dart` files under `test/`. Cover service and model logic with unit tests, visible interactions with widget tests, and important platform or end-to-end flows with integration tests where appropriate. Use fakes at external boundaries and sample financial data. Run relevant tests and `flutter analyze`; report existing failures separately. No numeric coverage threshold is currently defined.

## Security and Privacy

Keep credentials and personal financial data out of source, logs, fixtures, and commits. Store sensitive user-provided keys using the existing secure storage mechanism. Treat notification access as optional and process only notifications from apps the user selects.

Keep transaction details, raw alerts, and statements on the device during ordinary use. For analytics and AI, disclose the recipient and what data will be shared, require explicit user action, and send only the minimum scrubbed or aggregated data. Treat exported backups and diagnostics as sensitive. Clearly label unencrypted backups and let the user choose where to save them.

## Commits and Pull Requests

Write short, imperative commit subjects, for example `Add transaction import validation`. Keep changes focused. Pull requests should explain the problem and solution, link relevant issues, list checks and known limitations, and include screenshots for UI changes.
