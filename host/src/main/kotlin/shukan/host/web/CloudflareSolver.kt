// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Call
import okhttp3.HttpUrl
import shukan.host.HostCookies
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.locks.ReentrantLock

/**
 * Passes a site's Cloudflare check in one of the app's web views (Mihon's approach), then copies the
 * site's cookies into the host's jar and records the web view's User-Agent ([Clearances]).
 *
 * The app loads the page in a hidden WebKit view after deleting the site's old Cloudflare cookies (a
 * stale `cf_clearance` would look solved at once); most checks pass by themselves within seconds. If
 * not, after [HIDDEN_MS] the app shows the page in a sheet so the reader can tap the check. The solve
 * ends when a new `cf_clearance` appears, when the reader cancels, or after [TIMEOUT_MS].
 *
 * One solve runs at a time (each may show a sheet); a request that waited behind a solve of its own
 * site uses that result instead of solving again. Waiting stops when the OkHttp call is cancelled
 * (`host.cancel` or the call timeout), and the app's web view is told to stop.
 */
object CloudflareSolver {
    const val HIDDEN_MS = 10_000L
    const val TIMEOUT_MS = 100_000L
    private const val POLL_MS = 200L

    /** After a solve that did not pass, the same site is not tried again for this long (no sheet storms). */
    private const val RETRY_AFTER_MS = 15_000L

    private val lock = ReentrantLock(true)
    private val failedAt = java.util.concurrent.ConcurrentHashMap<String, Long>()

    /** The outcome of [solve]. */
    enum class Outcome { SOLVED, FAILED, UNAVAILABLE }

    /**
     * Solves the check at [url]. [seenGeneration] is [Clearances.generation] for the host from before the
     * request was sent, so a solve that finished meanwhile is reused. Throws IOException("Canceled") when
     * [call] is cancelled while waiting.
     */
    fun solve(
        url: HttpUrl,
        call: Call?,
        seenGeneration: Long,
    ): Outcome {
        if (!WebKit.available()) return Outcome.UNAVAILABLE
        while (!lock.tryLock(POLL_MS, TimeUnit.MILLISECONDS)) {
            if (call?.isCanceled() == true) throw IOException("Canceled")
        }
        try {
            if (Clearances.generation(url.host) != seenGeneration && Clearances.has(url)) return Outcome.SOLVED
            val host = url.host.lowercase()
            val lastFailure = failedAt[host]
            if (lastFailure != null && System.currentTimeMillis() - lastFailure < RETRY_AFTER_MS) return Outcome.FAILED
            val outcome = solveLocked(url, call)
            if (outcome == Outcome.FAILED) failedAt[host] = System.currentTimeMillis() else failedAt.remove(host)
            return outcome
        } finally {
            lock.unlock()
        }
    }

    private fun solveLocked(
        url: HttpUrl,
        call: Call?,
    ): Outcome {
        val started = System.currentTimeMillis()
        val done = CompletableFuture<JsonObject>()
        val target =
            WebKit.register { message ->
                if (message["type"]?.jsonPrimitive?.contentOrNull == "cf.done") done.complete(message)
            }
        try {
            val seed = HostCookies.cookiesFor(url.toString()).filterNot { WebCookies.isCloudflare(it.name) }
            val sent =
                WebKit.send("cf.solve", target) {
                    put("url", url.toString())
                    put("cookies", WebCookies.toJson(seed))
                    put("hiddenMs", HIDDEN_MS)
                    put("timeoutMs", TIMEOUT_MS)
                }
            if (!sent) return Outcome.UNAVAILABLE
            val result = await(done, call, target) ?: return Outcome.FAILED
            val ok = result["ok"]?.jsonPrimitive?.booleanOrNull == true
            val elapsed = System.currentTimeMillis() - started
            if (!ok) {
                val reason = result["reason"]?.jsonPrimitive?.contentOrNull ?: "failed"
                System.err.println("[web] Cloudflare check at ${url.host} not passed ($reason, ${elapsed} ms)")
                return Outcome.FAILED
            }
            val cookies = WebCookies.fromJson(result["cookies"])
            val userAgent = result["userAgent"]?.jsonPrimitive?.contentOrNull
            if (userAgent.isNullOrBlank() || cookies.none { it.name == "cf_clearance" }) {
                System.err.println("[web] Cloudflare check at ${url.host}: the app reported no clearance")
                return Outcome.FAILED
            }
            HostCookies.jar.removeMatching(url) { WebCookies.isCloudflare(it.name) }
            HostCookies.jar.addAll(cookies)
            Clearances.record(url.host, userAgent)
            val interactive = result["interactive"]?.jsonPrimitive?.booleanOrNull == true
            System.err.println(
                "[web] Cloudflare check at ${url.host} passed in $elapsed ms" + if (interactive) " (with the sheet)" else "",
            )
            return Outcome.SOLVED
        } finally {
            WebKit.unregister(target)
        }
    }

    /** Forgets earlier failures (tests, and the reader asking to try again). */
    fun forgetFailures() {
        failedAt.clear()
    }

    /** The app's answer, or null after the time limit (the app is told to stop). */
    private fun await(
        done: CompletableFuture<JsonObject>,
        call: Call?,
        target: Long,
    ): JsonObject? {
        // A little longer than the app's own limit, which normally answers first.
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(TIMEOUT_MS + 10_000L)
        while (true) {
            try {
                return done.get(POLL_MS, TimeUnit.MILLISECONDS)
            } catch (_: TimeoutException) {
                if (call?.isCanceled() == true) {
                    WebKit.send("cf.cancel", target)
                    throw IOException("Canceled")
                }
                if (System.nanoTime() - deadline >= 0) {
                    WebKit.send("cf.cancel", target)
                    return null
                }
            } catch (e: InterruptedException) {
                WebKit.send("cf.cancel", target)
                Thread.currentThread().interrupt()
                throw IOException("Canceled", e)
            }
        }
    }
}
