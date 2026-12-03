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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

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
            assertFalse(discardBackupTemp(root, file) { throw SecurityException("sample") })
            assertTrue(file.exists())
            assertTrue(discardBackupTemp(root, file))
            assertFalse(file.exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun failedLiveReleaseRetainsOwnershipAndFailedDisposeAbandonsIt() {
        val root = Files.createTempDirectory("backup-owned-test").toFile()
        try {
            val file = root.resolve("restore-sample.tmp").apply { writeText("sample") }
            val active = mutableSetOf(file.absolutePath)
            val owned = mutableSetOf(file.absolutePath)
            assertFalse(releaseOwnedBackupTemp(root, file, active, owned, false) { false })
            assertTrue(file.absolutePath in active && file.absolutePath in owned)
            assertTrue(releaseOwnedBackupTemp(root, file, active, owned, false))
            assertTrue(active.isEmpty() && owned.isEmpty())
            file.writeText("sample")
            active.add(file.absolutePath)
            owned.add(file.absolutePath)
            assertFalse(releaseOwnedBackupTemp(root, file, active, owned, true) { false })
            assertTrue(file.exists())
            assertTrue(active.isEmpty() && owned.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun closingAControllableBlockedInputLetsCopySettle() {
        val entered = CountDownLatch(1)
        val released = CountDownLatch(1)
        val completed = CountDownLatch(1)
        val failed = AtomicBoolean(false)
        val input = object : InputStream() {
            override fun read(): Int = throw UnsupportedOperationException()
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                entered.countDown()
                released.await()
                throw IOException("closed")
            }
            override fun close() { released.countDown() }
        }
        val worker = Thread {
            try { copyBackupBounded(input, ByteArrayOutputStream(), 10) }
            catch (_: IOException) { failed.set(true) }
            finally { completed.countDown() }
        }
        worker.start()
        try {
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            input.close()
            assertTrue(completed.await(2, TimeUnit.SECONDS))
            assertTrue(failed.get())
        } finally {
            input.close()
            worker.join(2000)
        }
    }

    @Test fun timeoutAndTeardownDispatchCancellationOnlyOnce() {
        val cancellation = CancellationDispatch()
        val calls = AtomicInteger()
        cancellation.dispatch { calls.incrementAndGet() }
        cancellation.dispatch { calls.incrementAndGet() }
        org.junit.Assert.assertEquals(1, calls.get())
    }

    @Test fun authorizedQueuedReleasesAreIdempotentButAbandonedFilesAreNot() {
        val root = Files.createTempDirectory("backup-release-race").toFile()
        try {
            val file = root.resolve("restore-sample.tmp").apply { writeText("sample") }
            val active = mutableSetOf(file.absolutePath)
            val owned = mutableSetOf(file.absolutePath)
            assertTrue(releaseOwnedBackupTemp(root, file, active, owned, false, true))
            assertTrue(releaseOwnedBackupTemp(root, file, active, owned, true, true))
            assertFalse(releaseOwnedBackupTemp(root, file, active, owned, false))
            file.writeText("sample")
            active.add(file.absolutePath)
            owned.add(file.absolutePath)
            assertFalse(releaseOwnedBackupTemp(root, file, active, owned, true, true) { false })
            assertFalse(releaseOwnedBackupTemp(root, file, active, owned, false, true))
            assertTrue(file.exists())
        } finally {
            root.deleteRecursively()
        }
    }
}
