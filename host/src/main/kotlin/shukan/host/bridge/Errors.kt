// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import eu.kanade.tachiyomi.network.HttpException
import eu.kanade.tachiyomi.network.interceptor.CloudflareChallengeException
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException

/**
 * A failure the bridge reports on purpose, with one of the error codes of
 * docs/bridge-contract.md section 6. [extra] holds the code's additional fields.
 */
class BridgeException(
    val code: String,
    message: String,
    val extra: JsonObject = JsonObject(emptyMap()),
    cause: Throwable? = null,
) : Exception(message, cause) {
    fun toJson(): JsonObject =
        buildJsonObject {
            put("code", code)
            put("message", message ?: code)
            extra.forEach { (key, value) -> put(key, value) }
        }

    companion object {
        fun invalid(
            argument: String,
            problem: String,
        ) = BridgeException(
            "invalidArguments",
            "Argument \"$argument\" $problem.",
            buildJsonObject { put("argument", argument) },
        )
    }
}

/** An exception thrown from inside an extension's own code (not by the host). */
class ExtensionFailure(
    cause: Throwable,
) : Exception(cause.message ?: cause.toString(), cause)

/** Runs a call into extension code; whatever it throws that is not understood becomes [ExtensionFailure]. */
inline fun <T> inExtension(block: () -> T): T =
    try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: BridgeException) {
        throw e
    } catch (e: Throwable) {
        throw ExtensionFailure(e)
    }

/**
 * The `stack` field of `extensionFailed` and `internal` errors: the failure and each of its causes
 * as "ClassName: message", each followed by its first few frames. For diagnosing extensions; short
 * on purpose (at most [MAX_STACK_LINES] lines).
 */
fun stackLines(failure: Throwable): JsonArray {
    val lines = mutableListOf<String>()
    var current: Throwable? = failure
    var depth = 0
    while (current != null && depth < 6 && lines.size < MAX_STACK_LINES) {
        val head = current.toString().lineSequence().first().take(200)
        lines += if (depth == 0) head else "Caused by: $head"
        current.stackTrace.take(FRAMES_PER_CAUSE).forEach { lines += "  at $it" }
        current = current.cause?.takeIf { it !== current }
        depth++
    }
    return JsonArray(lines.take(MAX_STACK_LINES).map { JsonPrimitive(it) })
}

private const val MAX_STACK_LINES = 40
private const val FRAMES_PER_CAUSE = 8

/** Turns anything thrown during a call into the contract's `error` object. */
fun describeFailure(failure: Throwable): JsonObject {
    val chain = generateSequence(failure) { it.cause?.takeIf { cause -> cause !== it } }.take(12).toList()

    // Only the bridge itself throws this as it is; one inside an extension's failure is the extension's own.
    if (failure is CancellationException) {
        return BridgeException("cancelled", "The call was cancelled.").toJson()
    }
    chain.firstNotNullOfOrNull { it as? BridgeException }?.let { return it.toJson() }
    chain.firstNotNullOfOrNull { it as? CloudflareChallengeException }?.let {
        return BridgeException(
            "cloudflare",
            "The site answered with a Cloudflare check instead of the content (HTTP ${it.status}); it is blocked or protected.",
            buildJsonObject {
                put("status", it.status)
                put("url", it.url)
            },
        ).toJson()
    }
    chain.firstNotNullOfOrNull { it as? HttpException }?.let {
        return BridgeException(
            "http",
            "The site answered with HTTP ${it.code}.",
            buildJsonObject { put("status", it.code) },
        ).toJson()
    }
    // A class the extension needs is missing or its static setup failed: that is the extension (or the
    // host's Android stand-ins), not the network, even when an I/O wrapper carries it.
    chain.firstNotNullOfOrNull { it as? LinkageError }?.let { error ->
        return BridgeException(
            "extensionFailed",
            "The extension failed: ${error.message ?: error.toString()}",
            buildJsonObject {
                put("exception", error.javaClass.name)
                put("stack", stackLines(error))
            },
        ).toJson()
    }
    // Order matters: the first match in the chain's exception types wins. A plain IOException may only
    // carry the real one (`await` wraps every failure in one), so it counts last.
    val kind =
        chain.firstNotNullOfOrNull { throwable ->
            when (throwable) {
                is UnknownHostException -> "dns"
                is SSLException -> "tls"
                is SocketTimeoutException, is InterruptedIOException -> "timeout"
                is ConnectException, is NoRouteToHostException -> "connect"
                else -> null
            }
        } ?: "other".takeIf { chain.any { it is java.io.IOException } }
    if (kind != null) {
        return BridgeException(
            "network",
            "The site could not be reached ($kind): ${failure.message ?: failure.toString()}",
            buildJsonObject { put("kind", kind) },
        ).toJson()
    }
    chain.firstNotNullOfOrNull { it as? ExtensionFailure }?.let { extension ->
        var cause: Throwable = extension.cause ?: extension
        while (cause is ExtensionFailure && cause.cause != null) cause = cause.cause!!
        return BridgeException(
            "extensionFailed",
            "The extension failed: ${cause.message ?: cause.toString()}",
            buildJsonObject {
                put("exception", cause.javaClass.name)
                put("stack", stackLines(cause))
            },
        ).toJson()
    }
    return BridgeException(
        "internal",
        "The host failed: ${failure.message ?: failure.toString()}",
        buildJsonObject {
            put("exception", failure.javaClass.name)
            put("stack", stackLines(failure))
        },
    ).toJson()
}
