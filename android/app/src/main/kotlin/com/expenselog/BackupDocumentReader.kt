package com.expenselog

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Standalone SAF bridge. The activity owns request-code routing and calls dispose. */
internal class BackupDocumentReader(private val activity: Activity, private val requestCode: Int) {
    companion object {
        const val MAX_BYTES = 32L * 1024 * 1024
        private const val DIRECTORY = "restore-imports"
        private const val PREFIX = "restore-"
        private val activeFiles = mutableSetOf<String>()
        private val copyExecutor = Executors.newSingleThreadExecutor()
        private val cancelExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS,
            ArrayBlockingQueue(1), ThreadPoolExecutor.DiscardPolicy())
        private val cleanupExecutor = Executors.newSingleThreadExecutor()
        private var globalCopyActive = false
        private const val DEADLINE_MS = 30000L
    }

    private val main = Handler(Looper.getMainLooper())
    private val directory = File(activity.cacheDir, DIRECTORY)
    private val ownedFiles = mutableSetOf<String>()
    @Volatile private var signal = CancellationSignal()
    @Volatile private var descriptor: ParcelFileDescriptor? = null
    @Volatile private var pending: MethodChannel.Result? = null
    private var copying = false
    @Volatile private var disposed = false
    private var cleanupFailed = false
    private var startupCleanupFailed = false
    private var cleanupPending = true
    private var generation = 0L
    private var cancellation = CancellationDispatch()

    init {
        cleanupExecutor.execute {
            var failed = false
            synchronized(activeFiles) {
                if (directory.exists()) {
                    val files = directory.listFiles()
                    if (files == null) failed = true
                    else for (file in files) {
                        if (file.absolutePath !in activeFiles && isOwnedBackupTemp(directory, file)) {
                            if (!discardBackupTemp(directory, file)) failed = true
                        }
                    }
                }
            }
            main.post { startupCleanupFailed = failed; cleanupFailed = failed; cleanupPending = false }
        }
    }

    /** Called on the main thread. Results contain a static status and, on success, a private path. */
    fun pick(result: MethodChannel.Result) {
        if (disposed) { result.success(mapOf("status" to "unavailable")); return }
        if (cleanupPending) { result.success(mapOf("status" to "busy")); return }
        if (cleanupFailed) { result.success(mapOf("status" to "cleanup_failed")); return }
        if (pending != null || copying || synchronized(activeFiles) { globalCopyActive || ownedFiles.isNotEmpty() }) {
            result.success(mapOf("status" to "busy")); return
        }
        pending = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            activity.startActivityForResult(intent, requestCode)
        } catch (_: ActivityNotFoundException) {
            finish(mapOf("status" to "unavailable"))
        } catch (_: SecurityException) {
            finish(mapOf("status" to "unavailable"))
        }
    }

    /** Returns false for unrelated activity results. Called on the main thread. */
    fun onActivityResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        if (code != requestCode) return false
        if (pending == null || disposed || copying) return true
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            finish(mapOf("status" to "cancelled"))
            return true
        }
        if (uri.scheme != "content") {
            finish(mapOf("status" to "unavailable"))
            return true
        }
        synchronized(activeFiles) {
            if (globalCopyActive) { finish(mapOf("status" to "busy")); return true }
            globalCopyActive = true
        }
        copying = true
        signal = CancellationSignal()
        cancellation = CancellationDispatch()
        val requestGeneration = ++generation
        main.postDelayed({
            if (generation == requestGeneration && copying && pending != null && !disposed) {
                finish(mapOf("status" to "timeout"))
                cancelCopy()
            }
        }, DEADLINE_MS)
        copyExecutor.execute { copy(uri) }
        return true
    }

    private fun copy(uri: Uri) {
        var file: File? = null
        var status = "unavailable"
        try {
            val size = activity.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null, signal)?.use { cursor ->
                val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (index >= 0 && cursor.moveToFirst() && !cursor.isNull(index)) cursor.getLong(index) else null
            }
            if (size != null && size > MAX_BYTES) throw BackupTooLarge()
            if (!directory.isDirectory && !directory.mkdirs() && !directory.isDirectory) {
                throw IOException("Temporary directory unavailable")
            }
            synchronized(activeFiles) {
                file = File.createTempFile(PREFIX, ".tmp", directory)
                activeFiles.add(file!!.absolutePath)
                ownedFiles.add(file!!.absolutePath)
            }
            val opened = activity.contentResolver.openFileDescriptor(uri, "r", signal) ?: throw IOException("Input unavailable")
            descriptor = opened
            ParcelFileDescriptor.AutoCloseInputStream(opened).use { source ->
                signal.throwIfCanceled()
                file!!.outputStream().use { output -> copyBackupBounded(source, output, MAX_BYTES) }
            }
            descriptor = null
            status = "ready"
        } catch (_: BackupTooLarge) {
            status = "too_large"
        } catch (_: IOException) {
            status = "unavailable"
        } catch (_: SecurityException) {
            status = "unavailable"
        } catch (_: IllegalArgumentException) {
            status = "unavailable"
        } catch (_: OperationCanceledException) {
            status = "cancelled"
        } catch (_: IllegalStateException) {
            status = "unavailable"
        } catch (_: UnsupportedOperationException) {
            status = "unavailable"
        } finally {
            descriptor = null
            val completedFile = file
            val removed = if (disposed || pending == null || status != "ready") {
                completedFile?.let { removeActive(it) } ?: true
            } else true
            synchronized(activeFiles) { globalCopyActive = false }
            main.post {
                copying = false
                if (disposed || pending == null || status != "ready") {
                    if (!removed) cleanupFailed = true
                    if (removed && completedFile != null && status == "ready") {
                        cleanupExecutor.execute { removeActive(completedFile) }
                    }
                    if (!disposed) finish(mapOf("status" to if (removed) status else "cleanup_failed"))
                } else {
                    finish(mapOf("status" to status, "path" to completedFile!!.absolutePath))
                }
            }
        }
    }

    private fun finish(value: Map<String, String>) {
        val result = pending ?: return
        pending = null
        result.success(value)
    }

    /** Release a successful copy after the consumer finishes reading it. */
    fun release(path: String, result: MethodChannel.Result) {
        val valid = synchronized(activeFiles) { path in ownedFiles && path in activeFiles }
        if (!valid) { result.success(mapOf("status" to "invalid_path")); return }
        cleanupExecutor.execute {
            val removed = removeActive(File(path))
            main.post {
                cleanupFailed = if (removed) startupCleanupFailed else true
                result.success(mapOf("status" to if (removed) "released" else "cleanup_failed"))
            }
        }
    }

    private fun removeActive(file: File): Boolean = synchronized(activeFiles) {
        releaseOwnedBackupTemp(directory, file, activeFiles, ownedFiles,
            abandonOnFailure = disposed, authorizedAtEnqueue = true)
    }

    private fun cancelCopy() {
        val requestSignal = signal
        val requestDescriptor = descriptor
        cancellation.dispatch {
            cancelExecutor.execute {
                requestSignal.cancel()
                try { requestDescriptor?.close() } catch (_: IOException) { }
            }
        }
    }

    /** Called on activity teardown; an active worker deletes its file on completion. */
    fun dispose(result: MethodChannel.Result? = null) {
        if (disposed) { result?.success(mapOf("status" to "cancelled")); return }
        disposed = true
        finish(mapOf("status" to "cancelled"))
        val wasCopying = copying
        if (wasCopying) cancelCopy()
        val paths = synchronized(activeFiles) { ownedFiles.toList() }
        cleanupExecutor.execute {
            var failed = false
            for (path in paths) if (!removeActive(File(path))) failed = true
            main.post { result?.success(mapOf("status" to when {
                failed -> "cleanup_failed"
                wasCopying -> "pending"
                else -> "cancelled"
            })) }
        }
    }
}
