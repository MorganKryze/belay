package cloud.libresoftware.belay

import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import com.getcapacitor.JSObject
import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import java.io.OutputStream
import kotlin.concurrent.thread

// The export, saved where the person picks through the system's own save picker
// (ACTION_CREATE_DOCUMENT): the web view saves no download. The page counts the file saved only
// once it is written here; a closed picker answers `saved: false`, a failed write rejects and the
// half-made document is removed.
class DocumentSave(private val plugin: Plugin) {
    private var picker: ActivityResultLauncher<String>? = null
    private var waiting: Pending? = null

    private class Pending(val call: PluginCall, val text: String)

    fun register() {
        picker = plugin.activity.registerForActivityResult(
            ActivityResultContracts.CreateDocument(MIME),
        ) { uri -> settle(uri) }
    }

    fun save(call: PluginCall) {
        val name = call.getString("name")
        val problem = check(name, call.getString("mime"))
        if (problem != null || name == null) return call.reject(problem ?: "name missing")
        val text = call.getString("text") ?: return call.reject("text missing")
        val launcher = picker ?: return call.reject("picker unavailable")
        plugin.activity.runOnUiThread {
            if (waiting != null) return@runOnUiThread call.reject("busy", "busy")
            waiting = Pending(call, text)
            launcher.launch(name)
        }
    }

    private fun settle(uri: Uri?) {
        val pending = waiting
        waiting = null
        val resolver = plugin.context.contentResolver
        when (picked(pending != null, uri)) {
            Picked.NOTHING -> Unit
            Picked.CANCELLED -> pending!!.call.resolve(JSObject().put("saved", false))
            // The activity was recreated with the picker open: no call waits for this document,
            // so the empty file it made goes.
            Picked.DISCARD -> runCatching { DocumentsContract.deleteDocument(resolver, uri!!) }
            // Off the main thread: a year of data is a few megabytes.
            Picked.WRITE -> thread {
                try {
                    write(
                        pending!!.text,
                        open = { resolver.openOutputStream(uri!!, "wt") ?: error("no stream") },
                        delete = { runCatching { DocumentsContract.deleteDocument(resolver, uri!!) } },
                    )
                    pending.call.resolve(JSObject().put("saved", true))
                } catch (e: Exception) {
                    pending!!.call.reject("write failed", e)
                }
            }
        }
    }

    enum class Picked { NOTHING, CANCELLED, DISCARD, WRITE }

    companion object {
        const val MIME = "application/json"

        // What a picker's answer asks for: a document with no call waiting for it is discarded.
        fun picked(waiting: Boolean, uri: Any?): Picked = when {
            uri == null -> if (waiting) Picked.CANCELLED else Picked.NOTHING
            waiting -> Picked.WRITE
            else -> Picked.DISCARD
        }

        // The text written, and the document removed only when a write that had begun fails: a
        // stream that never opened may stand for an earlier export the picker offered to
        // overwrite, which stays.
        fun write(text: String, open: () -> OutputStream, delete: () -> Unit) {
            val out = open()
            try {
                out.use { it.write(text.toByteArray(Charsets.UTF_8)) }
            } catch (e: Exception) {
                delete()
                throw e
            }
        }

        // What the page may ask: a plain name with no path in it, and the one type the export is.
        fun check(name: String?, mime: String?): String? = when {
            name.isNullOrBlank() -> "name missing"
            name.contains('/') -> "name invalid"
            mime != MIME -> "mime unsupported"
            else -> null
        }
    }
}
