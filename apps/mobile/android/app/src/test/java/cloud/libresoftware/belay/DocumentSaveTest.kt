package cloud.libresoftware.belay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class DocumentSaveTest {
    @Test
    fun aPlainNameAndTheExportsTypeAreAccepted() {
        assertNull(DocumentSave.check("Belay — tes données — 26 nov. 2026.json", "application/json"))
    }

    @Test
    fun aMissingOrPathLikeNameIsRefused() {
        assertEquals("name missing", DocumentSave.check(null, "application/json"))
        assertEquals("name missing", DocumentSave.check(" ", "application/json"))
        assertEquals("name invalid", DocumentSave.check("../x.json", "application/json"))
    }

    @Test
    fun anyOtherTypeIsRefused() {
        assertEquals("mime unsupported", DocumentSave.check("x.json", "text/csv"))
        assertEquals("mime unsupported", DocumentSave.check("x.json", null))
    }

    @Test
    fun aDocumentPickedWithNoCallWaitingIsRemoved() {
        assertEquals(DocumentSave.Picked.DISCARD, DocumentSave.picked(waiting = false, uri = "content://x"))
        assertEquals(DocumentSave.Picked.WRITE, DocumentSave.picked(waiting = true, uri = "content://x"))
        assertEquals(DocumentSave.Picked.CANCELLED, DocumentSave.picked(waiting = true, uri = null))
        assertEquals(DocumentSave.Picked.NOTHING, DocumentSave.picked(waiting = false, uri = null))
    }

    @Test
    fun aWrittenFileHoldsTheText() {
        val out = ByteArrayOutputStream()
        var deleted = false
        DocumentSave.write("{}", open = { out }, delete = { deleted = true })
        assertArrayEquals("{}".toByteArray(), out.toByteArray())
        assertFalse(deleted)
    }

    @Test
    fun aStreamThatNeverOpensLeavesTheDocumentAlone() {
        var deleted = false
        assertThrows(IOException::class.java) {
            DocumentSave.write("{}", open = { throw IOException("no") }, delete = { deleted = true })
        }
        assertFalse(deleted)
    }

    @Test
    fun aWriteThatFailsOnceOpenRemovesTheHalfMadeDocument() {
        var deleted = false
        val broken = object : OutputStream() {
            override fun write(b: Int) = throw IOException("disk full")
        }
        assertThrows(IOException::class.java) {
            DocumentSave.write("{}", open = { broken }, delete = { deleted = true })
        }
        assertTrue(deleted)
    }
}
