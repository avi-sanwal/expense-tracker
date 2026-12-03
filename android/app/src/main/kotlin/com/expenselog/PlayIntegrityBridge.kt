package com.expenselog

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.StandardIntegrityManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class PlayIntegrityBridge(context: Context, messenger: BinaryMessenger) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "com.expenselog/play_integrity")
    private val handler = Handler(Looper.getMainLooper())
    private val pending = mutableMapOf<MethodChannel.Result, Runnable>()

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "requestToken") {
                result.notImplemented()
            } else {
                val arguments = call.arguments as? Map<*, *>
                val project = arguments?.get("projectNumber") as? String
                val hash = arguments?.get("requestHash") as? String
                val number = project?.toLongOrNull()
                if (number == null || number <= 0 || project != number.toString() ||
                    hash == null || !hash.matches(Regex("[0-9a-f]{64}"))) {
                    result.error("invalid_request", "Invalid integrity request", null)
                } else {
                    request(number, hash, result)
                }
            }
        }
    }

    private fun finish(result: MethodChannel.Result, token: String?) {
        val deadline = pending.remove(result) ?: return
        handler.removeCallbacks(deadline)
        if (token == null || token.length !in 1..16384 ||
            !token.all { it in '!'..'~' }) {
            result.error("unavailable", "Play Integrity unavailable", null)
        } else {
            result.success(token)
        }
    }

    private fun request(project: Long, hash: String, result: MethodChannel.Result) {
        val deadline = Runnable { finish(result, null) }
        pending[result] = deadline
        handler.postDelayed(deadline, 60_000)
        try {
            val manager = IntegrityManagerFactory.createStandard(appContext)
            val prepare = StandardIntegrityManager.PrepareIntegrityTokenRequest.builder()
                .setCloudProjectNumber(project).build()
            manager.prepareIntegrityToken(prepare)
                .addOnSuccessListener { provider ->
                    if (!pending.containsKey(result)) return@addOnSuccessListener
                    try {
                        val request = StandardIntegrityManager.StandardIntegrityTokenRequest.builder()
                            .setRequestHash(hash).build()
                        provider.request(request)
                            .addOnSuccessListener { finish(result, it.token()) }
                            .addOnFailureListener { finish(result, null) }
                    } catch (_: IllegalArgumentException) {
                        finish(result, null)
                    } catch (_: IllegalStateException) {
                        finish(result, null)
                    } catch (_: SecurityException) {
                        finish(result, null)
                    }
                }
                .addOnFailureListener { finish(result, null) }
        } catch (_: IllegalArgumentException) {
            finish(result, null)
        } catch (_: IllegalStateException) {
            finish(result, null)
        } catch (_: SecurityException) {
            finish(result, null)
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        pending.keys.toList().forEach { finish(it, null) }
    }
}
