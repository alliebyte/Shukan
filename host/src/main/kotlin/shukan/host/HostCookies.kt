// SPDX-License-Identifier: MPL-2.0
package shukan.host

import eu.kanade.tachiyomi.network.MemoryCookieJar
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import shukan.host.web.Clearances
import shukan.host.web.WebCookies
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * The host's one cookie jar: every extension client (NetworkHelper), the `android.webkit.CookieManager`
 * stand-in, the Cloudflare solver and the app's web views share it, as Android's CookieManager is shared
 * by an app's WebViews and Mihon's HTTP client.
 *
 * Once `host.init` names a persistent folder ([configure]) the jar is kept in `cookies.json` there,
 * together with the Cloudflare clearances ([Clearances]), so a login or a solved check survives a
 * restart. Session cookies (no expiry) are kept too: Android's WebView keeps them until an app removes
 * them, and many sites keep their logins in one. Writes are batched (at most one every half second)
 * and go to a temporary file first, so a crash leaves the previous file.
 */
object HostCookies {
    private const val FILE_NAME = "cookies.json"
    private const val FORMAT = 1
    private const val WRITE_DELAY_MS = 500L

    val jar = MemoryCookieJar().also { it.onChange = { scheduleWrite() } }

    @Volatile
    private var file: File? = null

    private val writer =
        Executors.newSingleThreadScheduledExecutor { task ->
            Thread(task, "shukan-cookies").apply { isDaemon = true }
        }
    private var pending: ScheduledFuture<*>? = null

    /** Loads `cookies.json` from [directory] (if any) and keeps the jar there from now on. */
    @Synchronized
    fun configure(directory: File) {
        val target = File(directory, FILE_NAME)
        if (file == target) return
        directory.mkdirs()
        if (target.isFile) {
            try {
                load(Json.parseToJsonElement(target.readText()).jsonObject)
            } catch (e: IOException) {
                // Not damaged, only out of reach for now: leave the logins in it alone. The jar stays in memory.
                System.err.println("[host] cookies.json could not be opened (${e.message}); cookies are not saved this time")
                return
            } catch (e: Exception) {
                // A damaged file must not stop the host; it is replaced at the next write.
                System.err.println("[host] cookies.json could not be read (${e.javaClass.simpleName}); starting empty")
            }
        }
        file = target
        scheduleWrite()
    }

    private fun load(root: JsonObject) {
        if (root["format"]?.jsonPrimitive?.intOrNull != FORMAT) return
        val cookies = root["cookies"]?.jsonArray.orEmpty().mapNotNull { WebCookies.fromJson(it.jsonObject) }
        jar.addAll(cookies)
        root["clearances"]?.jsonObject?.let(Clearances::load)
    }

    /** Called by [Clearances] when it changes. */
    internal fun scheduleWrite() {
        if (file == null) return
        synchronized(writer) {
            if (pending != null) return
            pending = writer.schedule(::scheduledWrite, WRITE_DELAY_MS, TimeUnit.MILLISECONDS)
        }
    }

    /** A change made while this writes schedules the next write, so none is left out. */
    private fun scheduledWrite() {
        synchronized(writer) { pending = null }
        write()
    }

    /** Writes the file now (tests, and before the process may end). */
    fun flush() {
        synchronized(writer) {
            pending?.cancel(false)
            pending = null
        }
        write()
    }

    @Synchronized
    private fun write() {
        val target = file ?: return
        val text =
            buildJsonObject {
                put("format", FORMAT)
                put("cookies", JsonArray(jar.all().map(WebCookies::toJson)))
                put("clearances", Clearances.toJson())
            }.toString()
        try {
            val temporary = File(target.parentFile, "$FILE_NAME.tmp")
            temporary.writeText(text)
            if (!temporary.renameTo(target)) {
                target.delete()
                temporary.renameTo(target)
            }
        } catch (e: Exception) {
            System.err.println("[host] cookies.json could not be written: ${e.message}")
        }
    }

    /** The `Cookie` header value for [url], or null when there are no cookies. */
    fun get(url: String?): String? {
        val address = url?.toHttpUrlOrNull() ?: return null
        val cookies = jar.loadForRequest(address)
        return cookies.takeIf { it.isNotEmpty() }?.joinToString("; ") { "${it.name}=${it.value}" }
    }

    /** The cookies sent to [url], whole (for the bridge and the web views). */
    fun cookiesFor(url: String): List<Cookie> {
        val address = url.toHttpUrlOrNull() ?: return emptyList()
        return jar.loadForRequest(address)
    }

    /** Stores a `Set-Cookie`-style [value] for [url]. False if either does not parse. */
    fun set(
        url: String?,
        value: String?,
    ): Boolean {
        val address = url?.toHttpUrlOrNull() ?: return false
        val cookie = Cookie.parse(address, value ?: return false) ?: return false
        jar.saveFromResponse(address, listOf(cookie))
        return true
    }

    fun hasAny(): Boolean = jar.hasAny()

    /** Removes the cookies without an expiry date (CookieManager.removeSessionCookies); true if there were any. */
    fun removeSessionCookies(): Boolean = jar.removeAll { !it.persistent } > 0

    /** Removes every cookie and every Cloudflare clearance. */
    fun clear() {
        Clearances.clear()
        jar.clear()
    }

    /** Test hook: forget the persistent folder without writing. */
    internal fun detachForTests() {
        synchronized(writer) {
            pending?.cancel(false)
            pending = null
        }
        file = null
    }
}
