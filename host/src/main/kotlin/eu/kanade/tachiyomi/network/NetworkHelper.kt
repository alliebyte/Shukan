// SPDX-License-Identifier: MPL-2.0
// Shūkan's version of Mihon's NetworkHelper. Extensions ask for it through Injekt and use
// `client` (and the older `cloudflareClient`) for every request. It must live in this
// package under this name, because the extensions' compiled code refers to it by name.
package eu.kanade.tachiyomi.network

import eu.kanade.tachiyomi.network.interceptor.CancellationInterceptor
import eu.kanade.tachiyomi.network.interceptor.CloudflareInterceptor
import eu.kanade.tachiyomi.network.interceptor.UncaughtExceptionInterceptor
import eu.kanade.tachiyomi.network.interceptor.UserAgentInterceptor
import okhttp3.OkHttpClient
import shukan.host.SweepPacingInterceptor
import shukan.host.network.UrlSessionRouting
import java.util.concurrent.TimeUnit

class NetworkHelper {
    // The host's one jar, shared with the CookieManager stand-in and the app's web views, and kept on
    // disk once host.init names a persistent folder (shukan.host.HostCookies).
    val cookieJar: MemoryCookieJar = shukan.host.HostCookies.jar

    @Volatile
    private var userAgent: String = DEFAULT_USER_AGENT

    fun defaultUserAgentProvider(): String = userAgent

    // Can send the client's exchanges through URLSession (experimental, opt-in: shukan.host.network); first, so
    // every interceptor after it, including those extensions add to derived clients, still runs.
    private val urlSessionRouting = UrlSessionRouting()

    private val baseClientBuilder: OkHttpClient.Builder
        get() =
            OkHttpClient
                .Builder()
                .addInterceptor(urlSessionRouting)
                .cookieJar(cookieJar)
                .connectTimeout(30, TimeUnit.SECONDS)
                .readTimeout(30, TimeUnit.SECONDS)
                .callTimeout(2, TimeUnit.MINUTES)
                .addInterceptor(CancellationInterceptor())
                .addInterceptor(UncaughtExceptionInterceptor())
                .addInterceptor(UserAgentInterceptor(::defaultUserAgentProvider))
                // Some extensions refuse to run unless this exact class is in the chain.
                .addInterceptor(CloudflareInterceptor(setUserAgent = { userAgent = it }))
                // Only in the compatibility sweep, when it asks for per-host pacing (null otherwise).
                .apply { SweepPacingInterceptor.fromSystemProperties()?.let { addNetworkInterceptor(it) } }

    val client: OkHttpClient by lazy { baseClientBuilder.build().also(urlSessionRouting::adopt) }

    @Deprecated("The regular client handles Cloudflare by default")
    @Suppress("unused")
    val cloudflareClient: OkHttpClient by lazy { client }

    private companion object {
        const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/149.0.0.0 Mobile Safari/537.36"
    }
}
