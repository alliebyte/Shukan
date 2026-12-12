// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import shukan.host.natives.Natives
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * Where messages to and from the app's web views go. In the app this is the native channel
 * (app/Shukan/Natives/ShukanWeb.c, answered by WebKit in Swift); tests put a stand-in here.
 */
interface WebBackend {
    /** Whether web views exist at all (false: Cloudflare checks stay errors, `WebView` cannot load). */
    fun available(): Boolean

    /** Hands one JSON message to the app; false if it could not be delivered. Must not block. */
    fun send(message: String): Boolean

    /** The next message from the app, waiting at most [timeoutMillis]; null if none came. */
    fun next(timeoutMillis: Long): String?
}

internal object NativeWebBackend : WebBackend {
    override fun available(): Boolean =
        try {
            Natives.webAvailable()
        } catch (_: LinkageError) {
            false
        }

    override fun send(message: String): Boolean =
        try {
            Natives.webSend(message.toByteArray(Charsets.UTF_8))
        } catch (_: LinkageError) {
            false
        }

    override fun next(timeoutMillis: Long): String? =
        try {
            Natives.webNextEvent(timeoutMillis)?.toString(Charsets.UTF_8)
        } catch (_: LinkageError) {
            Thread.sleep(timeoutMillis)
            null
        }
}

/**
 * The host's end of the web view channel. Every web view and every Cloudflare solve gets a numeric
 * `target`; messages to the app carry an `op` and the target, messages from the app a `type` and the
 * target, and the bridge contract (section "Web views") lists them all. One daemon thread reads the
 * app's messages and hands each to its target's listener, which must return quickly.
 */
object WebKit {
    @Volatile
    var backend: WebBackend = NativeWebBackend

    private val targets = AtomicLong()
    private val listeners = ConcurrentHashMap<Long, (JsonObject) -> Unit>()

    @Volatile
    private var pump: Thread? = null

    fun available(): Boolean = backend.available()

    /** A new target whose messages from the app go to [listener] (on the channel's thread). */
    fun register(listener: (JsonObject) -> Unit): Long {
        val target = targets.incrementAndGet()
        listeners[target] = listener
        startPump()
        return target
    }

    fun unregister(target: Long) {
        listeners.remove(target)
    }

    /** Sends `{ "op": op, "target": target, … }`; false if the app could not take it. */
    fun send(
        op: String,
        target: Long,
        fields: JsonObjectBuilder.() -> Unit = {},
    ): Boolean {
        val message =
            buildJsonObject {
                put("op", op)
                put("target", target)
                fields()
            }
        return backend.send(message.toString())
    }

    @Synchronized
    private fun startPump() {
        if (pump?.isAlive == true) return
        pump =
            Thread(::run, "shukan-webkit").apply {
                isDaemon = true
                start()
            }
    }

    private fun run() {
        while (true) {
            val text =
                try {
                    backend.next(1_000)
                } catch (_: InterruptedException) {
                    return
                } catch (e: Throwable) {
                    System.err.println("[web] channel read failed: $e")
                    Thread.sleep(1_000)
                    null
                } ?: continue
            val message =
                try {
                    Json.parseToJsonElement(text).jsonObject
                } catch (e: Exception) {
                    System.err.println("[web] unreadable message from the app: ${e.message}")
                    continue
                }
            val target = message["target"]?.jsonPrimitive?.longOrNull ?: continue
            val listener = listeners[target] ?: continue
            try {
                listener(message)
            } catch (e: Throwable) {
                System.err.println("[web] listener for ${message["type"]?.jsonPrimitive?.contentOrNull} failed: $e")
            }
        }
    }
}
