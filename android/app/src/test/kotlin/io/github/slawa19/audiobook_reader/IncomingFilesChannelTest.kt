package io.github.slawa19.audiobook_reader

import java.io.IOException
import java.io.InputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class IncomingFilesChannelTest {
    @get:Rule
    val folder = TemporaryFolder()

    private class CountingStream(private val size: Long, private val failAtEnd: Boolean = false) : InputStream() {
        var count = 0L
            private set

        override fun read(): Int = error("Expected a buffered read")

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (count == size) {
                if (failAtEnd) throw IOException("Provider failed")
                return -1
            }
            val read = minOf(length.toLong(), size - count).toInt()
            count += read
            return read
        }
    }

    @Test
    fun acceptsExactLimit() {
        val limit = 1024L * 1024L + 1
        val target = folder.newFile()
        assertEquals(limit, copyBounded(CountingStream(limit), target, limit))
        assertEquals(limit, target.length())
    }

    @Test
    fun stopsAtFirstExcessByteAndDeletesCopy() {
        assertEquals(256L * 1024 * 1024, MAX_IMPORT_BYTES)
        val source = CountingStream(MAX_IMPORT_BYTES + 1, failAtEnd = true)
        val target = folder.newFile()
        val error = assertThrows(FileTooLargeException::class.java) {
            copyBounded(source, target, fileName = "huge.epub")
        }
        assertEquals("huge.epub", error.fileName)
        assertEquals(MAX_IMPORT_BYTES + 1, source.count)
        assertFalse(target.exists())
    }

    @Test
    fun deletesPartialCopyOnReadFailure() {
        val target = folder.newFile()
        val error = assertThrows(IOException::class.java) {
            copyBounded(CountingStream(70000, failAtEnd = true), target)
        }
        assertEquals("Provider failed", error.message)
        assertFalse(target.exists())
    }
}
