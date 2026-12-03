package com.expenselog

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

/** Standalone SAF bridge. The activity owns request-code routing and calls dispose. */
internal class BackupDocumentReader(private val activity: Activity, private val requestCode: Int) {
    companion object {
        const val MAX_BYTES = 32L * 1024 * 1024
        private const val DIRECTORY = "restore-imports"
        private const val PREFIX = "restore-"
        private val activeFiles = mutableSetOf<String>()
    }

    private val main = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private val directory = File(activity.cacheDir, DIRECTORY)
    private var pending: MethodChannel.Result? = null
    private var copying = false
    private var disposed = false
    private var cleanupFailed = false

    init {
        synchronized(activeFiles) {
            if (directory.exists()) {
                val files = directory.listFiles()
                if (files == null) cleanupFailed = true
                else for (file in files) {
                    if (file.absolutePath !in activeFiles && isOwnedBackupTemp(directory, file)) {
                        if (!discardBackupTemp(directory, file)) cleanupFailed = true
                    }
                }
            }
        }
    }

    /** Called on the main thread. Results contain a static status and, on success, a private path. */
    fun pick(result: MethodChannel.Result) {
        if (disposed) { result.success(mapOf("status" to "unavailable")); return }
        if (cleanupFailed) { result.success(mapOf("status" to "cleanup_failed")); return }
        if (pending != null || copying) { result.success(mapOf("status" to "busy")); return }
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
        copying = true
        executor.execute { copy(uri) }
        return true
    }

    private fun copy(uri: Uri) {
        var file: File? = null
        var status = "unavailable"
        try {
            val size = activity.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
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
            }
            val input = activity.contentResolver.openInputStream(uri) ?: throw IOException("Input unavailable")
            input.use { source -> file!!.outputStream().use { output -> copyBackupBounded(source, output, MAX_BYTES) } }
            status = "ready"
        } catch (_: BackupTooLarge) {
            status = "too_large"
        } catch (_: IOException) {
            status = "unavailable"
        } catch (_: SecurityException) {
            status = "unavailable"
        } catch (_: IllegalArgumentException) {
            status = "unavailable"
        }
        val completedFile = file
        main.post {
            copying = false
            if (disposed || pending == null || status != "ready") {
                val removed = completedFile?.let { removeActive(it) } ?: true
                if (!removed) cleanupFailed = true
                if (!disposed) finish(mapOf("status" to if (removed) status else "cleanup_failed"))
            } else {
                finish(mapOf("status" to status, "path" to completedFile!!.absolutePath))
            }
        }
    }

    private fun finish(value: Map<String, String>) {
        val result = pending ?: return
        pending = null
        result.success(value)
    }

    /** Release a successful copy after the consumer finishes reading it. */
    fun release(path: String): String = synchronized(activeFiles) {
        if (path !in activeFiles) return@synchronized "invalid_path"
        val file = File(path)
        if (!isOwnedBackupTemp(directory, file)) return@synchronized "invalid_path"
        if (!discardBackupTemp(directory, file)) {
            cleanupFailed = true
            return@synchronized "cleanup_failed"
        }
        activeFiles.remove(path)
        "released"
    }

    private fun removeActive(file: File): Boolean = synchronized(activeFiles) {
            val removed = discardBackupTemp(directory, file)
            activeFiles.remove(file.absolutePath)
            removed
    }

    /** Called on activity teardown; an active worker deletes its file on completion. */
    fun dispose() {
        if (disposed) return
        disposed = true
        finish(mapOf("status" to "cancelled"))
        executor.shutdown()
    }
}
