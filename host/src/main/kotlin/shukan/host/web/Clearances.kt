// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import okhttp3.HttpUrl
import shukan.host.HostCookies
import java.util.concurrent.ConcurrentHashMap

/**
 * The sites whose Cloudflare check a web view has passed, and the User-Agent it passed with.
 *
 * Cloudflare ties `cf_clearance` to the browser that earned it. While a site's clearance cookie is in
 * the jar, the host's client sends that site the solving web view's User-Agent (WebKit's own, so an
 * iPhone Safari one) instead of the extension's, and sends its plain requests through URLSession, the
 * same network stack as the web view (shukan.host.network). Attempt one found all three (a fresh solve,
 * the Safari User-Agent, URLSession) were needed for the clearance to be honoured.
 *
 * Kept with the cookies in `cookies.json` ([HostCookies]).
 */
object Clearances {
    private class Entry(
        val userAgent: String,
        val solvedAt: Long,
    )

    private val entries = ConcurrentHashMap<String, Entry>()
    private val generations = ConcurrentHashMap<String, Long>()

    /** Changes each time a clearance is recorded; a challenged request compares it to skip a second solve. */
    fun generation(host: String): Long = generations[host.lowercase()] ?: 0L

    fun record(
        host: String,
        userAgent: String,
    ) {
        val key = host.lowercase()
        entries[key] = Entry(userAgent, System.currentTimeMillis())
        generations.merge(key, 1L, Long::plus)
        HostCookies.scheduleWrite()
    }

    /** The User-Agent to send to [url]'s host, or null if it has no live clearance. */
    fun userAgentFor(url: HttpUrl): String? {
        val entry = entryFor(url.host.lowercase()) ?: return null
        val cleared = HostCookies.jar.loadForRequest(clearanceProbe(url)).any { it.name == "cf_clearance" }
        return if (cleared) entry.userAgent else null
    }

    /** The entry for [host] or, for a clearance recorded on a parent domain (`example.org`), that one. */
    private fun entryFor(host: String): Entry? {
        var name = host
        while (true) {
            entries[name]?.let { return it }
            val dot = name.indexOf('.')
            if (dot < 0 || name.indexOf('.', dot + 1) < 0) return null
            name = name.substring(dot + 1)
        }
    }

    fun has(url: HttpUrl): Boolean = userAgentFor(url) != null

    fun clear() {
        entries.clear()
        generations.replaceAll { _, value -> value + 1 }
    }

    fun toJson(): JsonObject =
        buildJsonObject {
            for ((host, entry) in entries) {
                put(
                    host,
                    buildJsonObject {
                        put("userAgent", entry.userAgent)
                        put("solvedAt", entry.solvedAt)
                    },
                )
            }
        }

    internal fun load(json: JsonObject) {
        for ((host, value) in json) {
            val fields = (value as? JsonObject) ?: continue
            val userAgent = fields["userAgent"]?.jsonPrimitive?.contentOrNull ?: continue
            val solvedAt = fields["solvedAt"]?.jsonPrimitive?.longOrNull ?: 0L
            entries[host.lowercase()] = Entry(userAgent, solvedAt)
        }
    }

    /** The clearance cookie is usually Secure: look it up as an https request to the same host. */
    private fun clearanceProbe(url: HttpUrl): HttpUrl = url.newBuilder().scheme("https").encodedPath("/").query(null).build()
}
