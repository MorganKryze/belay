package cloud.libresoftware.belay

import android.content.Intent
import android.webkit.JavascriptInterface
import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.CapacitorPlugin

// The page's native calls (native/plugin.ts), each handed to the part of the app that owns it.
// Every part is built on its first use, so a launch pays only for what the page asks.
@CapacitorPlugin(name = "BelayNative")
class BelayNativePlugin : Plugin() {
    private val tokens by lazy { Tokens(context) }
    private val signIn by lazy { SignIn(this) }
    private val session by lazy { SessionNotifier(context) }
    private val healthBridge by lazy { HealthBridge(this) }
    private val documentSave by lazy { DocumentSave(this) }

    override fun load() {
        // The sign-in, Health Connect and the save picker register their activity results here,
        // while the activity is still being created: Android refuses a registration once it has
        // started.
        signIn.register()
        healthBridge.register()
        documentSave.register()
        // The page scales its text by the font scale itself (theme-init.js), so the web view's
        // own zoom stays at 100 % and text grows once. Read here, before the bridge loads the page;
        // a change of the font scale restarts the activity, which reads it again.
        val scale = context.resources.configuration.fontScale
        bridge.webView.settings.textZoom = 100
        // The contrast is read when the page asks, not here: a change shows on its next read.
        bridge.webView.addJavascriptInterface(
            TextScale(scale) { readContrast(context) },
            "BelayText",
        )
    }

    override fun handleOnNewIntent(intent: Intent) {
        super.handleOnNewIntent(intent)
        signIn.onNewIntent(intent)
    }

    override fun handleOnResume() {
        super.handleOnResume()
        signIn.onResume()
    }

    @PluginMethod
    fun readToken(call: PluginCall) = tokens.read(call)

    @PluginMethod
    fun writeToken(call: PluginCall) = tokens.write(call)

    @PluginMethod
    fun clearToken(call: PluginCall) = tokens.clear(call)

    @PluginMethod
    fun authenticate(call: PluginCall) = signIn.start(call)

    @PluginMethod
    fun setLiveActivity(call: PluginCall) = session.show(call)

    @PluginMethod
    fun health(call: PluginCall) = healthBridge.handle(call)

    @PluginMethod
    fun saveDocument(call: PluginCall) = documentSave.save(call)
}

// What the page reads as window.BelayText: the font scale and whether contrast is increased,
// nothing else crosses.
class TextScale(private val scale: Float, private val contrast: () -> Boolean) {
    @JavascriptInterface fun scale(): Float = scale

    @JavascriptInterface fun contrast(): Boolean = contrast()
}
