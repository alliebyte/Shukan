// SPDX-License-Identifier: MPL-2.0
package shukan.host

import eu.kanade.tachiyomi.source.CatalogueSource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.asContextElement
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import shukan.host.bridge.BridgeException
import shukan.host.bridge.CallState
import shukan.host.bridge.Dispatcher
import shukan.host.bridge.ExtensionFailure
import shukan.host.bridge.HostState
import shukan.host.bridge.HostThreads
import shukan.host.bridge.IdleMemory
import shukan.host.bridge.describeFailure
import java.io.File

@Serializable
data class MangaSummary(
    val url: String,
    val title: String,
    val thumbnailUrl: String?,
)

@Serializable
data class PopularResult(
    val extension: String,
    val version: String,
    val source: String,
    val language: String,
    val nsfwExtension: Boolean,
    val page: Int,
    val hasNextPage: Boolean,
    val mangas: List<MangaSummary>,
    /** Time spent in the host for this call, in milliseconds. */
    val elapsedMs: Long,
)

@Serializable
data class BridgeError(
    val error: String,
    val type: String,
    val elapsedMs: Long,
)

/**
 * The one door the app calls into: [call] takes one JSON request and returns one JSON response,
 * as written down in docs/bridge-contract.md. [popular] is the single-purpose call the M1 demo
 * screen still uses; M3c replaces it.
 */
object Bridge {
    private val json = Json { prettyPrint = true }
    private const val DEFAULT_CALL_TIMEOUT_MS = 120_000L

    init {
        // A recovered copy of an exception would hide which exception an extension really threw.
        System.setProperty("kotlinx.coroutines.stacktrace.recovery", "false")
    }

    /**
     * [call] for the native transport: the request and the response as UTF-8 bytes. JNI's own
     * string functions use a modified UTF-8 that mangles characters outside the Basic
     * Multilingual Plane (an emoji in a title, for instance), so the app passes bytes.
     */
    @JvmStatic
    fun callUtf8(request: ByteArray): ByteArray = call(String(request, Charsets.UTF_8)).toByteArray(Charsets.UTF_8)

    /**
     * Runs one request of the bridge contract (`{"id", "method", "args"}`) and returns the
     * response (`{"id", "ok" | "error", "elapsedMs"}`). Never throws. Blocks until the answer is
     * ready; several calls may be in flight on different threads.
     */
    @JvmStatic
    fun call(requestJson: String): String {
        val start = System.nanoTime()
        var id: String? = null
        val outcome: JsonObject =
            try {
                val request =
                    try {
                        Json.parseToJsonElement(requestJson) as? JsonObject
                    } catch (e: Exception) {
                        null
                    } ?: throw BridgeException("invalidArguments", "The request is not a JSON object.")
                val requestId = (request["id"] as? JsonPrimitive)?.takeIf { it.isString && it.content.isNotEmpty() }?.content
                    ?: throw BridgeException.invalid("id", "must be a non-empty string")
                id = requestId
                val method = (request["method"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                    ?: throw BridgeException.invalid("method", "must be a string")
                val args = request["args"] as? JsonObject ?: JsonObject(emptyMap())
                val state = CallState()
                if (HostState.calls.putIfAbsent(requestId, state) != null) {
                    throw BridgeException.invalid("id", "is already used by a call in flight")
                }
                if (method != "host.cancel" && HostState.wasCancelledEarly(requestId)) state.cancel()
                val result =
                    try {
                        // Start only after CallState has the job, so even early cancellations stop it.
                        val work = HostThreads.scope.async(
                            CallState.current.asContextElement(state),
                            start = CoroutineStart.LAZY,
                        ) { Dispatcher.dispatch(method, args) }
                        state.job = work
                        val timeoutMs = System.getProperty("shukan.callTimeoutMs")?.toLongOrNull()
                            ?.takeIf { it > 0 } ?: DEFAULT_CALL_TIMEOUT_MS
                        val answer = try {
                            runBlocking {
                                if (method == "host.cancel") work.await()
                                else withTimeoutOrNull(timeoutMs) { work.await() }
                            }
                        } catch (t: Throwable) {
                            // The transport can fail before the coroutine receives the cancellation.
                            if (state.cancelled) throw CancellationException("The call was cancelled.", t)
                            throw t
                            // Not ours: the extension's own time limit ended, or it cancelled its own work.
                            if (t is CancellationException) throw ExtensionFailure(t)
                        }
                        if (answer == null) {
                            // The timed wait can end even if the worker is still executing.
                            val alreadyCancelled = state.cancelled
                            state.cancel()
                            if (alreadyCancelled) throw CancellationException("The call was cancelled.")
                            throw BridgeException("timeout", "The call exceeded its time limit of $timeoutMs ms.")
                        }
                        answer
                    } finally {
                        HostState.calls.remove(requestId, state)
                        IdleMemory.callEnded()
                    }
                JsonObject(mapOf("ok" to result))
            } catch (t: Throwable) {
                JsonObject(mapOf("error" to describeFailure(t)))
            }
        val response = LinkedHashMap<String, kotlinx.serialization.json.JsonElement>()
        id?.let { response["id"] = JsonPrimitive(it) }
        response.putAll(outcome)
        response["elapsedMs"] = JsonPrimitive((System.nanoTime() - start) / 1_000_000)
        return JsonObject(response).toString()
    }

    /**
     * Loads the extension in [extensionJar] and returns the first page of its popular titles as
     * JSON (a [PopularResult]), or a [BridgeError] as JSON if anything went wrong.
     */
    @JvmStatic
    fun popular(extensionJar: String, dataDirectory: String): String {
        val start = System.nanoTime()
        fun elapsed() = (System.nanoTime() - start) / 1_000_000
        return try {
            HostEnvironment.start(File(dataDirectory))
            val extension = ExtensionLoader.load(File(extensionJar))
            val source =
                extension.sources.firstOrNull() as? CatalogueSource
                    ?: error("${File(extensionJar).name} has no browsable source")
            val page = runBlocking { source.getPopularManga(1) }
            json.encodeToString(
                PopularResult(
                    extension = extension.info.packageName,
                    version = extension.info.versionName,
                    source = source.name,
                    language = source.lang,
                    nsfwExtension = extension.info.nsfw,
                    page = 1,
                    hasNextPage = page.hasNextPage,
                    mangas = page.mangas.map { MangaSummary(it.url, it.title, it.thumbnail_url) },
                    elapsedMs = elapsed(),
                ),
            )
        } catch (t: Throwable) {
            json.encodeToString(BridgeError(error = t.message ?: t.toString(), type = t.javaClass.name, elapsedMs = elapsed()))
        }
    }
}
