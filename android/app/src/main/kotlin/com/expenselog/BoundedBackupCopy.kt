package com.expenselog

import java.io.InputStream
import java.io.OutputStream
import java.io.File
import java.io.IOException

internal class BackupTooLarge : Exception()

internal fun isOwnedBackupTemp(directory: File, file: File): Boolean = try {
    val canonicalDirectory = directory.canonicalFile
    val canonical = file.canonicalFile
    file.absoluteFile.parentFile.canonicalFile == canonicalDirectory &&
        canonical.parentFile == canonicalDirectory && file.name == canonical.name &&
        canonical.name.startsWith("restore-") && canonical.name.endsWith(".tmp")
} catch (_: IOException) {
    false
}

internal fun discardBackupTemp(directory: File, file: File, delete: (File) -> Boolean = { it.delete() }): Boolean {
    if (!isOwnedBackupTemp(directory, file)) return false
    return delete(file) || !file.exists()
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
