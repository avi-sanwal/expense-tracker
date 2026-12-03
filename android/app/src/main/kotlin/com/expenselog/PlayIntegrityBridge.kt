package com.expenselog

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.StandardIntegrityException
import com.google.android.play.core.integrity.StandardIntegrityManager
import com.google.android.play.core.integrity.model.StandardIntegrityErrorCode
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class PlayIntegrityBridge(context: Context, messenger: BinaryMessenger) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "com.expenselog/play_integrity")
    private val handler = Handler(Looper.getMainLooper())
    private val state = IntegrityProviderState<StandardIntegrityManager.StandardIntegrityTokenProvider>()
    private var pending: MethodChannel.Result? = null
    private var deadline: Runnable? = null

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

    private fun finish(id: Long, token: String?) {
        if (!state.finish(id)) return
        deadline?.let(handler::removeCallbacks)
        deadline = null
        val result = pending ?: return
        pending = null
        if (token == null || token.length !in 1..16384 || !token.all { it in '!'..'~' }) {
            result.error("unavailable", "Play Integrity unavailable", null)
        } else {
            result.success(token)
        }
    }

    private fun request(project: Long, hash: String, result: MethodChannel.Result) {
        val id = state.begin(project)
        if (id == null) {
            result.error("unavailable", "Play Integrity unavailable", null)
            return
        }
        pending = result
        val timeout = Runnable {
            state.provider(id)?.let { state.invalidate(id, it) }
            if (state.abandon(id)) {
                deadline = null
                pending?.error("unavailable", "Play Integrity unavailable", null)
                pending = null
            }
        }
        deadline = timeout
        handler.postDelayed(timeout, 60_000)
        try {
            val provider = state.provider(id)
            if (provider != null) {
                requestToken(id, hash, provider)
            } else {
                val manager = IntegrityManagerFactory.createStandard(appContext)
                val prepare = StandardIntegrityManager.PrepareIntegrityTokenRequest.builder()
                    .setCloudProjectNumber(project).build()
                manager.prepareIntegrityToken(prepare)
                    .addOnSuccessListener { ready ->
                        if (state.prepared(id, ready)) requestToken(id, hash, ready)
                        else finish(id, null)
                    }
                    .addOnFailureListener { finish(id, null) }
            }
        } catch (_: IllegalArgumentException) {
            finish(id, null)
        } catch (_: IllegalStateException) {
            finish(id, null)
        } catch (_: SecurityException) {
            finish(id, null)
        }
    }

    private fun requestToken(id: Long, hash: String, provider: StandardIntegrityManager.StandardIntegrityTokenProvider) {
        try {
            val request = StandardIntegrityManager.StandardIntegrityTokenRequest.builder()
                .setRequestHash(hash).build()
            provider.request(request)
                .addOnSuccessListener { finish(id, it.token()) }
                .addOnFailureListener { error ->
                    if (error is StandardIntegrityException &&
                        error.errorCode == StandardIntegrityErrorCode.INTEGRITY_TOKEN_PROVIDER_INVALID) {
                        state.invalidate(id, provider)
                    }
                    finish(id, null)
                }
        } catch (_: IllegalArgumentException) {
            finish(id, null)
        } catch (_: IllegalStateException) {
            finish(id, null)
        } catch (_: SecurityException) {
            finish(id, null)
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        deadline?.let(handler::removeCallbacks)
        deadline = null
        pending?.error("unavailable", "Play Integrity unavailable", null)
        pending = null
        state.dispose()
    }
}
