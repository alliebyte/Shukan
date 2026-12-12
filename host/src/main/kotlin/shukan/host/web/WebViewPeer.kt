// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import shukan.host.HostCookies

/**
 * The host's half of one `android.webkit.WebView`: a WebKit view in the app, addressed by [target]. Each
 * method sends one message (bridge contract, "Web views"); what the app reports comes back to [events]
 * on the channel's thread. The view's cookies are the host's jar: they are copied into WebKit before each
 * load, and WebKit's cookies for the page come back with every finished load.
 */
class WebViewPeer(
    private val events: Events,
) {
    /** What the app reports about the view, decoded; called on the channel's thread. */
    interface Events {
        fun onPageStarted(url: String)

        fun onPageFinished(
            url: String,
            title: String?,
        )

        fun onProgress(progress: Int)

        fun onError(
            url: String,
            code: Int,
            description: String,
            mainFrame: Boolean,
        )

        fun onHttpError(
            url: String,
            status: Int,
            mainFrame: Boolean,
        )

        fun onEvalResult(
            callback: Long,
            value: String,
        )

        fun onJsCall(
            name: String,
            method: String,
            args: JsonArray,
        )

        fun onConsole(
            message: String,
            level: String,
            source: String,
            line: Int,
        )

        fun onShouldOverride(
            request: Long,
            url: String,
            mainFrame: Boolean,
            redirect: Boolean,
            gesture: Boolean,
            method: String,
        )
    }

    val target: Long = WebKit.register(::dispatch)

    /** False when the app has no web views; the WebView then reports every load as failed. */
    val available: Boolean = WebKit.send("view.create", target)

    fun settings(
        userAgent: String?,
        javaScript: Boolean,
        blockNetworkLoads: Boolean,
    ) {
        WebKit.send("view.settings", target) {
            if (userAgent != null) put("userAgent", userAgent)
            put("javaScript", javaScript)
            put("blockNetworkLoads", blockNetworkLoads)
        }
    }

    fun load(
        url: String,
        headers: Map<String, String>?,
    ): Boolean =
        WebKit.send("view.load", target) {
            put("url", url)
            if (!headers.isNullOrEmpty()) put("headers", buildJsonObject { headers.forEach { (k, v) -> put(k, v) } })
            put("cookies", cookiesFor(url))
        }

    fun loadData(
        baseUrl: String?,
        data: String,
        mimeType: String,
        encoding: String,
    ): Boolean =
        WebKit.send("view.loadData", target) {
            if (baseUrl != null) put("baseUrl", baseUrl)
            put("data", data)
            put("mimeType", mimeType)
            put("encoding", encoding)
            put("cookies", baseUrl?.let(::cookiesFor) ?: JsonArray(emptyList()))
        }

    fun evaluate(
        callback: Long,
        script: String,
    ): Boolean =
        WebKit.send("view.eval", target) {
            put("callback", callback)
            put("script", script)
        }

    fun addInterface(
        name: String,
        methods: List<String>,
    ) {
        WebKit.send("view.addInterface", target) {
            put("name", name)
            put("methods", JsonArray(methods.map(::JsonPrimitive)))
        }
    }

    fun removeInterface(name: String) {
        WebKit.send("view.removeInterface", target) { put("name", name) }
    }

    /** Answers a `view.shouldOverride` question: [allow] false cancels that navigation. */
    fun decide(
        request: Long,
        allow: Boolean,
    ) {
        WebKit.send("view.decide", target) {
            put("request", request)
            put("allow", allow)
        }
    }

    fun command(op: String) {
        WebKit.send(op, target)
    }

    fun destroy() {
        WebKit.send("view.destroy", target)
        WebKit.unregister(target)
    }

    private fun dispatch(message: JsonObject) {
        fun string(key: String) = message[key]?.jsonPrimitive?.contentOrNull
        fun flag(key: String) = message[key]?.jsonPrimitive?.booleanOrNull == true
        fun number(key: String) = message[key]?.jsonPrimitive?.longOrNull ?: 0L
        val url = string("url").orEmpty()
        when (string("type")) {
            "view.pageStarted" -> events.onPageStarted(url)
            "view.pageFinished" -> {
                // Stored before the extension hears of the load, so CookieManager already has them.
                storeCookies(message)
                events.onPageFinished(url, string("title"))
            }
            // Cookies the page changed after its load finished (a script's document.cookie reaches
            // WebKit's store a moment later).
            "view.cookies" -> storeCookies(message)
            "view.progress" -> events.onProgress(number("progress").toInt())
            "view.error" -> events.onError(url, number("code").toInt(), string("description").orEmpty(), flag("mainFrame"))
            "view.httpError" -> events.onHttpError(url, number("status").toInt(), flag("mainFrame"))
            "view.evalResult" -> events.onEvalResult(number("callback"), string("value") ?: "null")
            "view.jsCall" ->
                events.onJsCall(string("name").orEmpty(), string("method").orEmpty(), message["args"] as? JsonArray ?: JsonArray(emptyList()))
            "view.console" -> events.onConsole(string("message").orEmpty(), string("level") ?: "log", string("source").orEmpty(), number("line").toInt())
            "view.shouldOverride" ->
                events.onShouldOverride(number("request"), url, flag("mainFrame"), flag("redirect"), flag("gesture"), string("method") ?: "GET")
        }
    }

    private fun cookiesFor(url: String): JsonArray =
        if (url.toHttpUrlOrNull() == null) JsonArray(emptyList()) else WebCookies.toJson(HostCookies.cookiesFor(url))

    private companion object {
        /** Stores the cookies a finished load reported (the jar is the WebView's CookieManager). */
        private fun storeCookies(message: JsonObject) {
            val cookies = WebCookies.fromJson(message["cookies"])
            if (cookies.isNotEmpty()) HostCookies.jar.addAll(cookies)
        }
    }
}
