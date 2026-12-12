// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import okhttp3.Cookie

/**
 * Cookies as JSON, the same shape on the bridge (`cookies.get`, `cookies.set`), on the web view channel
 * and in `cookies.json`:
 *
 *     { "name": "sid", "value": "…", "domain": "example.org", "path": "/", "hostOnly": true,
 *       "secure": true, "httpOnly": true, "expiresAt": 1767225600000 }
 *
 * `domain` has no leading dot; `hostOnly` false means the cookie also goes to subdomains. `expiresAt`
 * (milliseconds since 1970) is left out for a session cookie.
 */
object WebCookies {
    fun toJson(cookie: Cookie): JsonObject =
        buildJsonObject {
            put("name", cookie.name)
            put("value", cookie.value)
            put("domain", cookie.domain)
            put("path", cookie.path)
            put("hostOnly", cookie.hostOnly)
            put("secure", cookie.secure)
            put("httpOnly", cookie.httpOnly)
            if (cookie.persistent) put("expiresAt", cookie.expiresAt)
        }

    fun toJson(cookies: List<Cookie>): JsonArray = JsonArray(cookies.map(::toJson))

    /** A cookie from its JSON, or null if a required field is missing or the values are not allowed. */
    fun fromJson(json: JsonObject): Cookie? =
        try {
            val name = json.string("name") ?: return null
            val value = json.string("value") ?: return null
            val domain = json.string("domain")?.removePrefix(".")?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
            Cookie
                .Builder()
                .name(name)
                .value(value)
                .apply { if (json.flag("hostOnly") == true) hostOnlyDomain(domain) else domain(domain) }
                .path(json.string("path")?.takeIf { it.startsWith("/") } ?: "/")
                .apply {
                    json["expiresAt"]?.jsonPrimitive?.longOrNull?.let { expiresAt(it) }
                    if (json.flag("secure") == true) secure()
                    if (json.flag("httpOnly") == true) httpOnly()
                }.build()
        } catch (_: IllegalArgumentException) {
            null
        } catch (_: NullPointerException) {
            null
        }

    fun fromJson(array: JsonElement?): List<Cookie> =
        (array as? JsonArray).orEmpty().mapNotNull { (it as? JsonObject)?.let(::fromJson) }

    /** Cloudflare's own cookies, which a fresh solve replaces. */
    fun isCloudflare(name: String): Boolean = name == "cf_clearance" || name.startsWith("__cf") || name.startsWith("cf_chl")

    private fun JsonObject.string(key: String): String? = this[key]?.jsonPrimitive?.contentOrNull

    private fun JsonObject.flag(key: String): Boolean? = this[key]?.jsonPrimitive?.booleanOrNull
}
