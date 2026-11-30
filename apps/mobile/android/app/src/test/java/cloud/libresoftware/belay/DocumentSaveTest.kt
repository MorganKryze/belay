package cloud.libresoftware.belay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
}
