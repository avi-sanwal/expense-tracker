# Personal Budget & Expense Log (Complete v1)

Local-first Flutter Android app built to the frozen v1 specification.

## Quick Setup (When You're at a Computer)
1. Unzip this folder and run:
   ```bash
   flutter create .
   flutter pub get
   flutter test
   flutter run
   ```
2. **Optional Android Notification Access:**
   - Copy `android_native_reference/NotificationCaptureService.kt` and `MainActivity.kt` into `android/app/src/main/kotlin/com/expenselog/`.
   - Register the service in `android/app/src/main/AndroidManifest.xml` with `android.permission.BIND_NOTIFICATION_LISTENER_SERVICE` and intent filter `android.service.notification.NotificationListenerService`.
   - Note: This uses **Notification Access** (never Accessibility Service) and is 100% optional.
