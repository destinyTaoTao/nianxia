package app.nianxia.nianxia

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class DocumentSourceTest {
    @get:Rule val files = TemporaryFolder()
    private val id = "ab792187-9e78-4f78-9538-fff493d37e90"
    private val name = "nianxia-$id.zip"

    @Test fun onlyPublishedExportFormatsCanLeaveThePrivateDirectory() {
        for ((kind, leaf, suffix) in listOf(
            Triple("backup", name, ".zip"),
            Triple("readable", name, ".zip"),
            Triple("encrypted", "$name.age", ".zip.age"),
            Triple("recovery", "recovery-$id.zip", ".zip"),
            Triple("diagnostics", "diagnostics-$id.jsonl", ".jsonl")
        )) {
            val source = DocumentSource.parse(kind, leaf)!!
            assertTrue(source.suggestedName.endsWith(suffix))
            val path = if (kind == "diagnostics") "nianxia/diagnostics/exports" else "nianxia/exports"
            val file = File(files.root, "$path/$leaf")
            file.parentFile!!.mkdirs()
            val original = ByteArray(156137) { it.toByte() }
            file.writeBytes(original)
            val sink = ByteArrayOutputStream()
            source.write(files.root) { sink }
            assertArrayEquals(original, sink.toByteArray())
            assertArrayEquals(original, file.readBytes())
        }
        for (leaf in listOf(null, "", "../$name", "/$name", "snapshot.sqlite", "$name.partial",
            "$name.age", "diagnostics-$id.jsonl", "recovery-$id.zip", "nianxia-1.zip", "$name\n")) {
            assertNull(DocumentSource.parse("backup", leaf))
        }
        assertNull(DocumentSource.parse(null, name))
        assertNull(DocumentSource.parse("unknown", name))
        assertNull(DocumentSource.parse("recovery", "recovery-$id.wav"))
        assertNull(DocumentSource.parse("encrypted", name))
        assertNotNull(DocumentSource.parse("encrypted", "$name.age"))
    }

    @Test fun sourceMissingOrLinkedNeverOpensTheOutput() {
        val source = DocumentSource.parse("backup", name)!!
        val other = files.newFile("private").apply { writeText("private") }
        val dir = files.newFolder("nianxia", "exports")
        val archive = File(dir, name)
        fun rejected() {
            assertThrows(IOException::class.java) {
                source.write(files.root) { error("must not open output") }
            }
        }
        rejected()
        archive.createNewFile()
        rejected()
        archive.delete()
        Files.createSymbolicLink(archive.toPath(), other.toPath())
        rejected()
        Files.delete(archive.toPath())
        Files.delete(dir.toPath())
        val neighbor = files.newFolder("neighbor")
        File(neighbor, name).writeBytes(byteArrayOf(1))
        Files.createSymbolicLink(dir.toPath(), neighbor.toPath())
        rejected()
        assertEquals("private", other.readText())
    }

    @Test fun largeExportWritesBoundedChunksAndClosesBeforeReportingSuccess() {
        val folder = files.newFolder("nianxia", "exports")
        val file = File(folder, name)
        val source = DocumentSource.parse("readable", name)!!
        file.outputStream().use { out ->
            val block = ByteArray(65536)
            repeat(128) { out.write(block) }
            out.write(12)
        }
        var size = 0L
        var closed = false
        source.write(files.root) {
            object : OutputStream() {
                override fun write(value: Int) = error("single-byte write")
                override fun write(data: ByteArray, offset: Int, count: Int) {
                    assertTrue(count in 1..65536)
                    size += count
                }
                override fun close() { closed = true }
            }
        }
        assertTrue(closed)
        assertEquals(file.length(), size)
    }

    @Test fun nullStreamPartialWriteAndCloseFailureAreNeverSuccess() {
        val folder = files.newFolder("nianxia", "exports")
        val source = DocumentSource.parse("backup", name)!!
        val file = File(folder, name)
        file.writeBytes(ByteArray(200000))
        assertThrows(IOException::class.java) { source.write(files.root) { null } }
        for (failAtClose in listOf(false, true)) {
            var closed = false
            assertThrows(IOException::class.java) {
                source.write(files.root) {
                    object : OutputStream() {
                        override fun write(value: Int) {
                            if (!failAtClose) throw IOException("disk full")
                        }
                        override fun close() {
                            closed = true
                            if (failAtClose) throw IOException("close failed")
                        }
                    }
                }
            }
            assertTrue(closed)
            assertEquals(200000L, file.length())
        }
    }
}
