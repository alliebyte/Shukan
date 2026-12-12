// SPDX-License-Identifier: MPL-2.0
// Shūkan: detects Cloudflare's browser check and, where the app has web views, passes it in one
// (shukan.host.web.CloudflareSolver) and repeats the request with the site's new cookies. Where it
// cannot be passed the call ends with CloudflareChallengeException (bridge error `cloudflare`).
// Extensions also check that a class with this name is in their client's chain (some move it to the
// end of the interceptors), so it has to exist under this name either way.
package eu.kanade.tachiyomi.network.interceptor

import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import shukan.host.HostCookies
import shukan.host.network.HttpTransport
import shukan.host.network.UrlSessionRouting
import shukan.host.web.Clearances
import shukan.host.web.CloudflareSolver
import java.io.IOException

/** Thrown when a site answers with Cloudflare's browser check instead of the content. */
class CloudflareChallengeException(
    val status: Int,
    val url: String,
) : IOException("Cloudflare check at $url (HTTP $status)")

class CloudflareInterceptor(
    @Suppress("unused") private val setUserAgent: (String) -> Unit,
) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val original = chain.request()
        val host = original.url.host
        val seen = Clearances.generation(host)
        val response = chain.proceed(withClearanceUserAgent(original, original.url))
        if (!isChallenge(response)) return response
        val status = response.code
        // After a redirect the check may be another site's: that is the one to pass.
        val challenged = response.request.url
        val url = challenged.toString()
        response.close()

        // Still on Java's sockets, a check at a site that already has a clearance (a redirect's target)
        // needs no new solve: the call goes through URLSession.
        if (UrlSessionRouting.canReroute(original) && Clearances.has(challenged) && HttpTransport.urlSessionFor(challenged)) {
            throw UrlSessionRouting.Reroute()
        }
        val since = if (challenged.host == host) seen else Clearances.generation(challenged.host)
        when (CloudflareSolver.solve(challenged, chain.call(), since)) {
            CloudflareSolver.Outcome.SOLVED -> Unit
            else -> throw CloudflareChallengeException(status, url)
        }
        // The clearance belongs to WebKit's network stack: when this call is on Java's sockets but
        // could go through URLSession, the routing interceptor starts it again there.
        if (UrlSessionRouting.canReroute(original) && HttpTransport.urlSessionFor(challenged)) {
            throw UrlSessionRouting.Reroute()
        }
        // Among the network interceptors on Java's sockets the request cannot be sent twice; the next
        // call goes out with the clearance.
        if (chain.connection() != null) throw CloudflareChallengeException(status, url)
        val again = chain.proceed(withJarCookies(withClearanceUserAgent(original, challenged)))
        if (isChallenge(again)) {
            val code = again.code
            again.close()
            throw CloudflareChallengeException(code, url)
        }
        return again
    }

    /**
     * The request with the solving web view's User-Agent while its host, or the site it was sent on
     * to ([challenged]), has a clearance.
     */
    private fun withClearanceUserAgent(
        request: Request,
        challenged: HttpUrl,
    ): Request {
        val userAgent = Clearances.userAgentFor(request.url) ?: Clearances.userAgentFor(challenged) ?: return request
        if (request.header("User-Agent") == userAgent) return request
        return request.newBuilder().header("User-Agent", userAgent).build()
    }

    /**
     * The request with the jar's cookies, the new clearance among them, where this interceptor runs
     * after OkHttp's BridgeInterceptor (in the routed list): there the request still carries the
     * cookies from before the check. Before the bridge the request is left alone; the bridge sets each
     * hop's.
     */
    private fun withJarCookies(request: Request): Request {
        if (!UrlSessionRouting.afterBridge(request)) return request
        val cookies = HostCookies.jar.loadForRequest(request.url)
        if (cookies.isEmpty()) return request
        return request.newBuilder().header("Cookie", cookies.joinToString("; ") { "${it.name}=${it.value}" }).build()
    }

    /**
     * Mihon's own check: status 403 or 503 with a Cloudflare `Server` header, except that the answer
     * has to be a page: a site's own refusal passed through Cloudflare (often JSON from an API) is not
     * a check. `cf-mitigated: challenge` is Cloudflare's explicit marker where it is sent. A plain
     * Cloudflare ban looks the same as a challenge, so this can report a false positive.
     */
    private fun isChallenge(response: Response): Boolean {
        if (response.header("cf-mitigated").equals("challenge", ignoreCase = true)) return true
        if (response.code != 403 && response.code != 503) return false
        if (response.header("Server")?.startsWith("cloudflare", ignoreCase = true) != true) return false
        val type = response.body.contentType()
        return type == null || type.subtype == "html"
    }
}
