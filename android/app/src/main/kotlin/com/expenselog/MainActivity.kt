package com.expenselog

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var playIntegrityBridge: PlayIntegrityBridge? = null
    private var backupReader: BackupDocumentReader? = null
    private var backupChannel: MethodChannel? = null
    private val backupRequestCode = 49173

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        backupReader = BackupDocumentReader(this, backupRequestCode)
        backupChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.expenselog/backup_document")
        backupChannel?.setMethodCallHandler { call, result ->
            val reader = backupReader
            if (reader == null) {
                result.success(mapOf("status" to "unavailable"))
            } else when (call.method) {
                "pick" -> reader.pick(result)
                "release" -> {
                    val path = call.argument<String>("path")
                    if (path == null) result.success(mapOf("status" to "invalid_path"))
                    else reader.release(path, result)
                }
                else -> result.notImplemented()
            }
        }

        playIntegrityBridge = PlayIntegrityBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.expenselog/notifications_control")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasNotificationAccess" -> {
                        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                            manager.isNotificationListenerAccessGranted(
                                ComponentName(this, NotificationCaptureService::class.java),
                            )
                        } else {
                            packageName in NotificationManagerCompat.getEnabledListenerPackages(this)
                        }
                        result.success(granted)
                    }
                    "openNotificationSettings" -> {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(true)
                    }
                    "getSelectedNotificationAppLabels" -> {
                        val labels = selectedNotificationPackages().map { packageName ->
                            try {
                                val application = packageManager.getApplicationInfo(packageName, 0)
                                packageManager.getApplicationLabel(application).toString()
                            } catch (_: PackageManager.NameNotFoundException) {
                                packageName
                            }
                        }.sortedBy { it.lowercase() }
                        result.success(labels)
                    }
                    "getNotificationApps" -> {
                        val selected = selectedNotificationPackages()
                        val launcherIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                        val apps = packageManager.queryIntentActivities(launcherIntent, 0)
                            .distinctBy { it.activityInfo.packageName }
                            .map {
                                val packageName = it.activityInfo.packageName
                                mapOf(
                                    "packageName" to packageName,
                                    "label" to it.loadLabel(packageManager).toString(),
                                    "selected" to (packageName in selected),
                                )
                            }
                            .sortedBy { (it["label"] as String).lowercase() }
                        result.success(apps)
                    }
                    "setNotificationApps" -> {
                        val packages = call.arguments as? List<*>
                        if (packages == null || packages.any { it !is String || it.isBlank() }) {
                            result.error("invalid_packages", "Expected a list of package names", null)
                            return@setMethodCallHandler
                        }
                        val saved = getSharedPreferences(NotificationCaptureService.PREFERENCES, MODE_PRIVATE)
                            .edit()
                            .putStringSet(NotificationCaptureService.ALLOWED_PACKAGES, packages.filterIsInstance<String>().toSet())
                            .commit()
                        if (saved) result.success(null)
                        else result.error("save_failed", "Could not save notification app selection", null)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.expenselog/notifications_stream")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    NotificationCaptureService.onNotificationText = { text ->
                        runOnUiThread { events?.success(text) }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    NotificationCaptureService.onNotificationText = null
                }
            })
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        backupChannel?.setMethodCallHandler(null)
        backupChannel = null
        backupReader?.dispose()
        backupReader = null
        playIntegrityBridge?.dispose()
        playIntegrityBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (backupReader?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun selectedNotificationPackages(): Set<String> =
        getSharedPreferences(NotificationCaptureService.PREFERENCES, MODE_PRIVATE)
            .getStringSet(NotificationCaptureService.ALLOWED_PACKAGES, emptySet())?.toSet() ?: emptySet()
}
