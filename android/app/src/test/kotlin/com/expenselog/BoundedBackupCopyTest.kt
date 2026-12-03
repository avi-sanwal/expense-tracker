package com.expenselog

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files

class BoundedBackupCopyTest {
    @Test fun acceptsExactlyTheLimit() {
        val bytes = ByteArray(16385) { (it % 127).toByte() }
        val output = ByteArrayOutputStream()
        copyBackupBounded(ByteArrayInputStream(bytes), output, bytes.size.toLong())
        assertArrayEquals(bytes, output.toByteArray())
    }

    @Test fun rejectsOneByteOverTheLimit() {
        assertThrows(BackupTooLarge::class.java) {
            copyBackupBounded(ByteArrayInputStream(ByteArray(16386)), ByteArrayOutputStream(), 16385)
        }
    }

    @Test fun propagatesReadErrors() {
        val input = object : InputStream() {
            override fun read(): Int = throw IOException("sample")
        }
        assertThrows(IOException::class.java) { copyBackupBounded(input, ByteArrayOutputStream(), 10) }
    }

    @Test fun acceptsOnlyCanonicalDedicatedTemporaryFiles() {
        val root = Files.createTempDirectory("backup-store-test").toFile()
        try {
            val directory = root.resolve("restore-imports").apply { mkdir() }
            val owned = directory.resolve("restore-sample.tmp").apply { writeText("sample") }
            assertTrue(isOwnedBackupTemp(directory, owned))
            assertFalse(isOwnedBackupTemp(directory, directory.resolve("other.tmp")))
            assertFalse(isOwnedBackupTemp(directory, root.resolve("restore-sample.tmp")))
            assertFalse(isOwnedBackupTemp(directory, directory.resolve("../restore-sample.tmp")))
            val outside = root.resolve("outside.tmp").apply { writeText("sample") }
            val link = directory.resolve("restore-link.tmp")
            Files.createSymbolicLink(link.toPath(), outside.toPath())
            assertFalse(isOwnedBackupTemp(directory, link))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun cancellationCleanupReportsFailureAndCanBeRetried() {
        val root = Files.createTempDirectory("backup-cancel-test").toFile()
        try {
            val file = root.resolve("restore-sample.tmp").apply { writeText("sample") }
            assertFalse(discardBackupTemp(root, file) { false })
            assertTrue(file.exists())
            assertTrue(discardBackupTemp(root, file))
            assertFalse(file.exists())
        } finally {
            root.deleteRecursively()
        }
    }
}
