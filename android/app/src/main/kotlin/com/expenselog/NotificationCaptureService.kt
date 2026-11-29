package com.expenselog

import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

class NotificationCaptureService : NotificationListenerService() {
    companion object {
        const val PREFERENCES = "notification_sources"
        const val ALLOWED_PACKAGES = "allowed_packages"
        var onNotificationText: ((String) -> Unit)? = null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val notification = sbn ?: return
        val allowedPackages = getSharedPreferences(PREFERENCES, MODE_PRIVATE)
            .getStringSet(ALLOWED_PACKAGES, emptySet()) ?: emptySet()
        if (notification.packageName !in allowedPackages) return

        val extras = notification.notification?.extras ?: return
        val title = extras.getCharSequence("android.title")?.toString() ?: ""
        val text = extras.getCharSequence("android.text")?.toString() ?: ""
        val combined = "$title $text".trim()
        if (combined.isNotEmpty()) {
            onNotificationText?.invoke(combined)
        }
    }
}
