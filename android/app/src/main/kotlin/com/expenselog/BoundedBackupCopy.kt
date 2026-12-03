package com.expenselog

import java.io.InputStream
import java.io.OutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean

internal class BackupTooLarge : Exception()

internal class CancellationDispatch {
    private val sent = AtomicBoolean(false)
    fun dispatch(action: () -> Unit) {
        if (sent.compareAndSet(false, true)) action()
    }
}

internal fun isOwnedBackupTemp(directory: File, file: File): Boolean = try {
    val canonicalDirectory = directory.canonicalFile
    val canonical = file.canonicalFile
    file.absoluteFile.parentFile.canonicalFile == canonicalDirectory &&
        canonical.parentFile == canonicalDirectory && file.name == canonical.name &&
        canonical.name.startsWith("restore-") && canonical.name.endsWith(".tmp")
} catch (_: IOException) {
    false
} catch (_: SecurityException) {
    false
}

internal fun discardBackupTemp(directory: File, file: File, delete: (File) -> Boolean = { it.delete() }): Boolean = try {
    isOwnedBackupTemp(directory, file) && (delete(file) || !file.exists())
} catch (_: SecurityException) {
    false
}

internal fun releaseOwnedBackupTemp(
    directory: File, file: File, active: MutableSet<String>, owned: MutableSet<String>,
    abandonOnFailure: Boolean, authorizedAtEnqueue: Boolean = false,
    delete: (File) -> Boolean = { it.delete() },
): Boolean {
    val path = file.absolutePath
    if (path !in active || path !in owned) {
        return try {
            authorizedAtEnqueue && isOwnedBackupTemp(directory, file) && !file.exists()
        } catch (_: SecurityException) {
            false
        }
    }
    val removed = discardBackupTemp(directory, file, delete)
    if (removed || abandonOnFailure) {
        active.remove(path)
        owned.remove(path)
    }
    return removed
}

internal fun copyBackupBounded(input: InputStream, output: OutputStream, maximum: Long) {
    require(maximum >= 0)
    val buffer = ByteArray(8192)
    var total = 0L
    while (true) {
        val count = input.read(buffer)
        if (count < 0) break
        if (count == 0) continue
        if (count.toLong() > maximum - total) throw BackupTooLarge()
        output.write(buffer, 0, count)
        total += count
    }
}
