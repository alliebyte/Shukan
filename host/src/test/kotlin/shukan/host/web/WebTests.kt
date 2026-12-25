// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import eu.kanade.tachiyomi.network.NetworkHelper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import shukan.host.Bridge
import shukan.host.HostCookies
import shukan.host.MainThread
import shukan.host.network.HttpTransport
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.URI
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import kotlin.system.exitProcess

/*
 * Tests of the Cloudflare solver, the shared cookie jar, the cookie bridge methods and the
 * android.webkit.WebView stand-in, as a plain program like the contract tests:
 *
 *     WebTestsKt          (run by host/contract-tests.sh after the contract fixtures)
 *
 * The app's web views are replaced by FakeWebKit, which answers the channel's messages the way the
 * Swift side does (bridge contract, "Web views") but "solves" a check by asking the test server for a
 * clearance instead of running the page's JavaScript. The server stands in for a Cloudflare-protected
 * site (403 + `cf-mitigated: challenge` until the request carries a clearance cookie made for its
 * User-Agent), a banned site and a site with a login. Everything runs on 127.0.0.1.
 */

private var failures = 0
private var checks = 0

private fun check(
    name: String,
    ok: Boolean,
    detail: () -> String = { "" },
) {
    checks++
    if (ok) {
        println("  ok    $name")
    } else {
        failures++
        println("  FAIL  $name\n${detail().prependIndent("        ")}")
    }
}

private const val FAKE_UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

private fun token(userAgent: String?): String =
    MessageDigest.getInstance("SHA-256").digest((userAgent ?: "").toByteArray()).joinToString("") { "%02x".format(it) }.take(16)

/** A Cloudflare-like site, a banned site and a site with a login. */
private class Site {
    val server: HttpServer = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    val base get() = "http://127.0.0.1:${server.address.port}"
    val seenAgents = CopyOnWriteArrayList<String>()
    val challenges = AtomicInteger()

    /** Requests to `localhost` that carried a cookie only 127.0.0.1 was given. */
    val leakedCookies = AtomicInteger()

    init {
        server.executor = Executors.newCachedThreadPool { Thread(it).apply { isDaemon = true } }
        server.createContext("/") { exchange -> handle(exchange) }
        server.start()
    }

    private fun cookies(exchange: HttpExchange): Map<String, String> =
        exchange.requestHeaders["Cookie"].orEmpty().flatMap { it.split(";") }.mapNotNull {
            val parts = it.trim().split("=", limit = 2)
            if (parts.size == 2) parts[0] to parts[1] else null
        }.toMap()

    private fun send(
        exchange: HttpExchange,
        status: Int,
        body: String,
        headers: Map<String, String> = emptyMap(),
    ) {
        val bytes = body.toByteArray()
        if ("Content-Type" !in headers) exchange.responseHeaders.add("Content-Type", "text/html; charset=utf-8")
        headers.forEach { (k, v) -> exchange.responseHeaders.add(k, v) }
        exchange.sendResponseHeaders(status, bytes.size.toLong())
        exchange.responseBody.use { it.write(bytes) }
    }

    private fun handle(exchange: HttpExchange) {
        val path = exchange.requestURI.path
        val agent = exchange.requestHeaders.getFirst("User-Agent")
        val jar = cookies(exchange)
        if (exchange.requestHeaders.getFirst("Host")?.startsWith("localhost") == true && "sid" in jar) leakedCookies.incrementAndGet()
        when {
            // A redirect to another site (localhost) behind a check.
            path.startsWith("/to-localhost/") -> {
                val target = "http://localhost:${server.address.port}/cf/${path.removePrefix("/to-localhost/")}"
                send(exchange, 302, "moved", mapOf("Location" to target))
            }
            path.startsWith("/cf/") -> {
                seenAgents += agent ?: ""
                if (jar["cf_clearance"] == token(agent) && path == "/cf/then-away") {
                    send(exchange, 302, "moved", mapOf("Location" to "http://localhost:${server.address.port}/page"))
                } else if (jar["cf_clearance"] == token(agent)) {
                    send(exchange, 200, "content $path for $agent")
                } else {
                    challenges.incrementAndGet()
                    send(exchange, 403, "<title>Just a moment...</title>", mapOf("Server" to "cloudflare", "cf-mitigated" to "challenge"))
                }
            }
            path == "/cf-solve" ->
                send(
                    exchange,
                    200,
                    "solved",
                    mapOf("Set-Cookie" to "cf_clearance=${token(agent)}; Path=/; Max-Age=3600; HttpOnly"),
                )
            // A site's own refusal, served through Cloudflare (no challenge marker, not a page).
            path == "/api-refused" ->
                send(exchange, 403, "{\"error\":true}", mapOf("Server" to "cloudflare", "Content-Type" to "application/json"))
            path.startsWith("/ban/") -> send(exchange, 403, "Access denied", mapOf("Server" to "cloudflare"))
            path == "/login" -> send(exchange, 200, "<title>Welcome</title>", mapOf("Set-Cookie" to "sid=member-1; Path=/; HttpOnly"))
            path == "/member" -> if (jar["sid"] == "member-1") send(exchange, 200, "members only") else send(exchange, 401, "log in")
            path == "/page" -> send(exchange, 200, "<html><head><title>Fixture Page</title></head><body>hi</body></html>", mapOf("Set-Cookie" to "seen=yes; Path=/"))
            else -> send(exchange, 404, "not found")
        }
    }
}

/** The app's web views, as the Swift side answers the channel. */
private class FakeWebKit(
    private val site: Site,
) : WebBackend {
    enum class Mode { SOLVE, FAIL, HANG }

    @Volatile var mode = Mode.SOLVE

    @Volatile var present = true
    val events = LinkedBlockingQueue<String>()
    val sent = CopyOnWriteArrayList<JsonObject>()
    val solves = AtomicInteger()
    val cancels = AtomicInteger()
    val decisions = ConcurrentHashMap<Long, Boolean>()
    val interfaces = ConcurrentHashMap<Long, List<String>>()
    private val worker = Executors.newCachedThreadPool { Thread(it).apply { isDaemon = true } }

    override fun available(): Boolean = present

    override fun send(message: String): Boolean {
        if (!present) return false
        val json = Json.parseToJsonElement(message).jsonObject
        sent += json
        val op = json["op"]!!.jsonPrimitive.content
        val target = json["target"]!!.jsonPrimitive.long
        when (op) {
            "cf.solve" -> {
                solves.incrementAndGet()
                worker.execute { solve(target, json) }
            }
            "cf.cancel" -> cancels.incrementAndGet()
            "view.load" -> worker.execute { load(target, json["url"]!!.jsonPrimitive.content) }
            "view.loadData" -> worker.execute { finished(target, json["baseUrl"]?.jsonPrimitive?.contentOrNull ?: "about:blank", "Data", JsonArray(emptyList())) }
            "view.eval" ->
                post(target, "view.evalResult") {
                    put("callback", json["callback"]!!.jsonPrimitive.long)
                    put("value", Json.encodeToString(JsonPrimitive.serializer(), JsonPrimitive("eval:" + json["script"]!!.jsonPrimitive.content)))
                }
            "view.addInterface" -> interfaces[target] = json["methods"]!!.jsonArray.map { it.jsonPrimitive.content }
            "view.decide" -> decisions[json["request"]!!.jsonPrimitive.long] = json["allow"]!!.jsonPrimitive.content.toBoolean()
        }
        return true
    }

    override fun next(timeoutMillis: Long): String? = events.poll(timeoutMillis, TimeUnit.MILLISECONDS)

    fun post(
        target: Long,
        type: String,
        fields: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit = {},
    ) {
        events.put(
            buildJsonObject {
                put("type", type)
                put("target", target)
                fields()
            }.toString(),
        )
    }

    private fun solve(
        target: Long,
        message: JsonObject,
    ) {
        when (mode) {
            Mode.HANG -> return
            Mode.FAIL -> post(target, "cf.done") {
                put("ok", false)
                put("reason", "blocked")
            }
            Mode.SOLVE -> {
                val url = message["url"]!!.jsonPrimitive.content.toHttpUrl()
                val connection = URI("${site.base}/cf-solve").toURL().openConnection() as HttpURLConnection
                connection.setRequestProperty("User-Agent", FAKE_UA)
                val setCookie = connection.getHeaderField("Set-Cookie")
                connection.inputStream.close()
                val value = setCookie.substringAfter("cf_clearance=").substringBefore(";")
                post(target, "cf.done") {
                    put("ok", true)
                    put("userAgent", FAKE_UA)
                    put("interactive", false)
                    putJsonArray("cookies") {
                        add(
                            buildJsonObject {
                                put("name", "cf_clearance")
                                put("value", value)
                                put("domain", url.host)
                                put("path", "/")
                                put("hostOnly", true)
                                put("secure", false)
                                put("httpOnly", true)
                                put("expiresAt", System.currentTimeMillis() + 3_600_000)
                            },
                        )
                    }
                }
            }
        }
    }

    private fun load(
        target: Long,
        url: String,
    ) {
        if (url.contains("navigate-away")) {
            post(target, "view.shouldOverride") {
                put("request", 77)
                put("url", "$url#next")
                put("mainFrame", true)
            }
            return
        }
        post(target, "view.pageStarted") { put("url", url) }
        val connection = URI(url).toURL().openConnection() as HttpURLConnection
        val setCookie = connection.getHeaderField("Set-Cookie")
        val body = connection.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
        val title = Regex("<title>(.*?)</title>").find(body)?.groupValues?.get(1)
        val cookies =
            if (setCookie == null) {
                JsonArray(emptyList())
            } else {
                JsonArray(
                    listOf(
                        buildJsonObject {
                            put("name", setCookie.substringBefore("="))
                            put("value", setCookie.substringAfter("=").substringBefore(";"))
                            put("domain", URI(url).host)
                            put("path", "/")
                            put("hostOnly", true)
                        },
                    ),
                )
            }
        finished(target, url, title, cookies)
    }

    private fun finished(
        target: Long,
        url: String,
        title: String?,
        cookies: JsonArray,
    ) {
        post(target, "view.pageFinished") {
            put("url", url)
            if (title != null) put("title", title)
            put("cookies", cookies)
        }
    }
}

private fun waitFor(
    timeoutMs: Long = 5_000,
    condition: () -> Boolean,
): Boolean {
    val deadline = System.currentTimeMillis() + timeoutMs
    while (System.currentTimeMillis() < deadline) {
        if (condition()) return true
        Thread.sleep(10)
    }
    return condition()
}

private fun bridge(
    method: String,
    args: JsonObject,
): JsonObject {
    val request =
        buildJsonObject {
            put("id", "web-$method")
            put("method", method)
            put("args", args)
        }
    return Json.parseToJsonElement(Bridge.call(request.toString())).jsonObject
}

private fun resetSite() {
    HostCookies.clear()
    CloudflareSolver.forgetFailures()
}

fun main() {
    val site = Site()
    val fake = FakeWebKit(site)
    WebKit.backend = fake
    val data = Files.createTempDirectory("shukan-web-tests").toFile()
    val persistent = java.io.File(data, "persistent")
    val init =
        bridge(
            "host.init",
            buildJsonObject {
                put("dataDirectory", data.path)
                put("contractVersion", 1)
                put("persistentDirectory", persistent.path)
            },
        )
    check("host.init with persistentDirectory", init["ok"] != null) { init.toString() }
    val client = Injekt.get<NetworkHelper>().client

    fun get(
        path: String,
        userAgent: String? = null,
    ): Pair<Int, String> {
        val request = Request.Builder().url(site.base + path).apply { if (userAgent != null) header("User-Agent", userAgent) }.build()
        client.newCall(request).execute().use { return it.code to it.body.string() }
    }

    fun cloudflareFailure(path: String): Throwable? =
        try {
            get(path)
            null
        } catch (e: Throwable) {
            e
        }

    println("Cloudflare")
    fake.present = false
    val unavailable = cloudflareFailure("/cf/a")
    check("without web views a check stays a cloudflare error", unavailable is eu.kanade.tachiyomi.network.interceptor.CloudflareChallengeException) {
        "$unavailable"
    }
    fake.present = true

    resetSite()
    val first = get("/cf/a")
    check("a check is passed and the request repeated", first.first == 200 && first.second.startsWith("content /cf/a")) { "$first" }
    check("one solve for one check", fake.solves.get() == 1) { "${fake.solves.get()}" }
    val solveMessage = fake.sent.last { it["op"]?.jsonPrimitive?.content == "cf.solve" }
    check("the solve names the page and the hidden phase", solveMessage["url"]?.jsonPrimitive?.content == "${site.base}/cf/a" &&
        solveMessage["hiddenMs"]?.jsonPrimitive?.long == CloudflareSolver.HIDDEN_MS) { "$solveMessage" }
    check("the clearance cookie is in the shared jar", CookieManager.getInstance().getCookie(site.base)?.contains("cf_clearance=") == true) {
        "${CookieManager.getInstance().getCookie(site.base)}"
    }
    check("the web view's User-Agent is recorded", Clearances.userAgentFor("${site.base}/".toHttpUrl()) == FAKE_UA)
    val second = get("/cf/b", userAgent = "Extension/1.0")
    check("later requests pass without a new solve", second.first == 200 && fake.solves.get() == 1) { "$second ${fake.solves.get()}" }
    check("later requests carry the web view's User-Agent, not the extension's", second.second.endsWith(FAKE_UA)) { second.second }

    resetSite()
    val before = fake.solves.get()
    val results = CopyOnWriteArrayList<Int>()
    val workers = (1..4).map { i -> thread { results += runCatching { get("/cf/many-$i").first }.getOrDefault(-1) } }
    workers.forEach { it.join(15_000) }
    check("four requests challenged together solve once", fake.solves.get() - before == 1 && results.all { it == 200 }) {
        "solves ${fake.solves.get() - before}, results $results"
    }

    resetSite()
    fake.mode = FakeWebKit.Mode.FAIL
    val failed = cloudflareFailure("/cf/fail")
    check("a check the web view cannot pass is a cloudflare error", failed is eu.kanade.tachiyomi.network.interceptor.CloudflareChallengeException) { "$failed" }
    val solvesAfterFailure = fake.solves.get()
    cloudflareFailure("/cf/fail-again")
    check("the same site is not tried again at once", fake.solves.get() == solvesAfterFailure)
    fake.mode = FakeWebKit.Mode.SOLVE
    CloudflareSolver.forgetFailures()
    check("after forgetting the failure it is solved", runCatching { get("/cf/fail") }.getOrNull()?.first == 200)

    resetSite()
    fake.mode = FakeWebKit.Mode.HANG
    val cancelsBefore = fake.cancels.get()
    val call = client.newCall(Request.Builder().url("${site.base}/cf/hang").build())
    val started = System.nanoTime()
    var hangFailure: Throwable? = null
    val hanging = thread { hangFailure = runCatching { call.execute().close() }.exceptionOrNull() }
    Thread.sleep(400)
    call.cancel()
    hanging.join(5_000)
    val waitedMs = (System.nanoTime() - started) / 1_000_000
    check("cancelling the call stops waiting for the solve", hangFailure is IOException && waitedMs < 2_000) { "$hangFailure after $waitedMs ms" }
    check("and tells the web view to stop", waitFor { fake.cancels.get() == cancelsBefore + 1 })
    fake.mode = FakeWebKit.Mode.SOLVE
    CloudflareSolver.forgetFailures()

    resetSite()
    val banned = cloudflareFailure("/ban/x")
    check("a ban without a challenge marker still asks the web view, and fails", banned is IOException)
    fake.mode = FakeWebKit.Mode.SOLVE

    // A client with network interceptors of its own, the Cloudflare interceptor among them (after
    // OkHttp's BridgeInterceptor has already set the request's cookies).
    val movedClient =
        client.newBuilder().apply {
            val cloudflare = interceptors().filterIsInstance<eu.kanade.tachiyomi.network.interceptor.CloudflareInterceptor>()
            interceptors().removeAll(cloudflare)
            cloudflare.forEach { addNetworkInterceptor(it) }
            addNetworkInterceptor { it.proceed(it.request()) }
        }.build()

    fun getMoved(path: String): Pair<Int, String> =
        movedClient.newCall(Request.Builder().url(site.base + path).build()).execute().use { it.code to it.body.string() }
    resetSite()
    val movedExchanges = HttpTransport.urlSessionExchanges.get()
    val moved = runCatching { getMoved("/cf/network") }
    val movedRouted = HttpTransport.urlSessionExchanges.get() > movedExchanges
    check("with the Cloudflare interceptor among the network interceptors, the repeated request carries the clearance",
        moved.getOrNull()?.first == 200) { "$moved" }

    resetSite()
    get("/login")
    val redirected = runCatching { get("/to-localhost/r") }
    check("a check on the site a redirect leads to is passed for that site",
        redirected.getOrNull()?.first == 200 && Clearances.has("http://localhost/".toHttpUrl()) && !Clearances.has("${site.base}/".toHttpUrl())) {
        "$redirected"
    }
    val solvesAfterRedirect = fake.solves.get()
    val again = runCatching { get("/to-localhost/r2") }
    check("a later call through the same redirect needs no new solve", again.getOrNull()?.first == 200 && fake.solves.get() == solvesAfterRedirect) {
        "$again, ${fake.solves.get() - solvesAfterRedirect} solves"
    }

    resetSite()
    get("/login")
    // A client the routing leaves on Java (its own DNS), so the request is repeated in place.
    val ownDns = client.newBuilder().dns { okhttp3.Dns.SYSTEM.lookup(it) }.build()
    // The extension sets Host itself, as some do.
    val away =
        runCatching {
            val request = Request.Builder().url("${site.base}/cf/then-away").header("Host", site.base.removePrefix("http://")).build()
            ownDns.newCall(request).execute().use { it.code }
        }
    check("the first site's cookies do not follow a redirect after the check", away.getOrNull() == 200 && site.leakedCookies.get() == 0) {
        "$away, ${site.leakedCookies.get()} leaks"
    }

    resetSite()
    val solvesBeforeRefusal = fake.solves.get()
    val refused = runCatching { get("/api-refused") }
    check("a JSON 403 through Cloudflare is the site's answer, not a check", refused.getOrNull()?.first == 403 && fake.solves.get() == solvesBeforeRefusal) {
        "$refused"
    }

    println("Transport")
    if (HttpTransport.urlSessionFor("${site.base}/".toHttpUrl()) || runCatching { shukan.host.natives.Natives.httpAvailable() }.getOrDefault(false)) {
        resetSite()
        val exchanges = HttpTransport.urlSessionExchanges.get()
        val routed = get("/cf/route")
        check("after a solve the repeated request goes through URLSession", routed.first == 200 && HttpTransport.urlSessionExchanges.get() > exchanges) {
            "$routed, exchanges ${HttpTransport.urlSessionExchanges.get() - exchanges}"
        }
        val exchangesAfter = HttpTransport.urlSessionExchanges.get()
        get("/cf/route-2")
        check("and so do later requests to the cleared site", HttpTransport.urlSessionExchanges.get() > exchangesAfter)
        check("and from among the network interceptors it goes through URLSession too", movedRouted)
        // An extension's network interceptor adds a second User-Agent after the Cloudflare one.
        val twoAgents =
            client.newBuilder().addNetworkInterceptor { it.proceed(it.request().newBuilder().addHeader("User-Agent", "Extra/1.0").build()) }.build()
        val exchangesBefore = HttpTransport.urlSessionExchanges.get()
        val doubled = runCatching { twoAgents.newCall(Request.Builder().url(site.base + "/cf/two-agents").build()).execute().use { it.code to it.body.string() } }
        check("a second User-Agent line still goes through URLSession with the clearance's",
            doubled.getOrNull()?.first == 200 && doubled.getOrNull()?.second?.endsWith(FAKE_UA) == true &&
                HttpTransport.urlSessionExchanges.get() > exchangesBefore) {
            "$doubled, exchanges ${HttpTransport.urlSessionExchanges.get() - exchangesBefore}"
        }
    } else {
        println("  skip  URLSession checks (native transport not linked)")
    }

    println("Cookies")
    resetSite()
    check("before logging in the members page refuses", get("/member").first == 401)
    val set =
        bridge(
            "cookies.set",
            buildJsonObject {
                putJsonArray("cookies") {
                    add(
                        buildJsonObject {
                            put("name", "sid")
                            put("value", "member-1")
                            put("domain", "127.0.0.1")
                            put("path", "/")
                            put("hostOnly", true)
                            put("httpOnly", true)
                        },
                    )
                }
            },
        )
    check("cookies.set stores a session cookie from a web view login", set["ok"]?.jsonObject?.get("stored")?.jsonPrimitive?.int == 1) { "$set" }
    check("the extension's client then sends it", get("/member") == (200 to "members only"))
    val got = bridge("cookies.get", buildJsonObject { put("url", "${site.base}/member") })
    val gotCookies = got["ok"]?.jsonObject?.get("cookies")?.jsonArray.orEmpty()
    check("cookies.get returns it whole", gotCookies.size == 1 && gotCookies[0].jsonObject["name"]?.jsonPrimitive?.content == "sid" &&
        gotCookies[0].jsonObject["expiresAt"] == null && gotCookies[0].jsonObject["hostOnly"]?.jsonPrimitive?.content == "true") { "$got" }
    val badUrl = bridge("cookies.get", buildJsonObject { put("url", "not a url") })
    check("cookies.get refuses a bad url", badUrl["error"]?.jsonObject?.get("code")?.jsonPrimitive?.content == "invalidArguments") { "$badUrl" }
    get("/cf/persist")
    HostCookies.flush()
    val file = java.io.File(persistent, "cookies.json")
    val saved = Json.parseToJsonElement(file.readText()).jsonObject
    val savedNames = saved["cookies"]!!.jsonArray.map { it.jsonObject["name"]!!.jsonPrimitive.content }.toSet()
    check("cookies.json keeps the session cookie and the clearance", "sid" in savedNames && "cf_clearance" in savedNames) { "$savedNames" }
    check("cookies.json keeps the clearance's User-Agent", saved["clearances"]?.jsonObject?.get("127.0.0.1")?.jsonObject?.get("userAgent")?.jsonPrimitive?.content == FAKE_UA) {
        "${saved["clearances"]}"
    }
    // A restart: forget everything in memory, then read the file again.
    HostCookies.detachForTests()
    HostCookies.clear()
    check("forgotten in memory", get("/member").first == 401)
    file.setReadable(false)
    HostCookies.configure(persistent)
    get("/cf/persist")
    HostCookies.flush()
    file.setReadable(true)
    check("a cookies.json that cannot be read for a moment is not overwritten", "\"sid\"" in file.readText())
    HostCookies.detachForTests()
    HostCookies.clear()
    HostCookies.configure(persistent)
    check("after reading cookies.json again the login is kept", get("/member").first == 200)
    val solvesBeforeRestart = fake.solves.get()
    check("and the clearance too, with no new solve", get("/cf/after-restart").first == 200 && fake.solves.get() == solvesBeforeRestart)
    CookieManager.getInstance().removeSessionCookies(null)
    check("removeSessionCookies drops the session cookie only", get("/member").first == 401 && Clearances.has("${site.base}/".toHttpUrl()))
    val cleared = bridge("cookies.clear", JsonObject(emptyMap()))
    check("cookies.clear empties the jar and the clearances", cleared["ok"] != null && !HostCookies.hasAny() && !Clearances.has("${site.base}/".toHttpUrl()))
    fun clearanceFromBrowser(userAgent: String?) =
        bridge(
            "cookies.set",
            buildJsonObject {
                putJsonArray("cookies") {
                    add(
                        buildJsonObject {
                            put("name", "cf_clearance")
                            put("value", "from-the-website-view")
                            put("domain", "127.0.0.1")
                            put("path", "/")
                            put("hostOnly", true)
                            put("httpOnly", true)
                            put("expiresAt", System.currentTimeMillis() + 3_600_000)
                        },
                    )
                }
                if (userAgent != null) put("userAgent", userAgent)
            },
        )
    clearanceFromBrowser(null)
    check("a cf_clearance set without a User-Agent records no clearance", !Clearances.has("${site.base}/".toHttpUrl()))
    clearanceFromBrowser("Website View UA")
    check("with the website view's User-Agent it is recorded for the site", Clearances.userAgentFor("${site.base}/".toHttpUrl()) == "Website View UA")
    bridge("cookies.clear", JsonObject(emptyMap()))

    println("WebView")
    resetSite()
    val mainOk = runBlocking { withContext(Dispatchers.Main) { MainThread.isCurrent() } }
    check("Dispatchers.Main runs on the host's main thread", mainOk)
    val immediateOk = runBlocking { withContext(Dispatchers.Main.immediate) { MainThread.isCurrent() } }
    check("Dispatchers.Main.immediate too", immediateOk)

    CookieManager.getInstance().setCookie(site.base, "pre=1; Path=/")
    // As in Android's CookieManager (a browser's): name, domain and path tell cookies apart, not their flags.
    val shop = "https://shop.invalid/list/one"
    fun sent(vararg cookies: String): String? {
        cookies.forEach { CookieManager.getInstance().setCookie(shop, it) }
        return CookieManager.getInstance().getCookie(shop)
    }
    val replaced = sent("login=old; Path=/", "login=new; Path=/; Secure")
    check("a cookie that comes back as Secure replaces the old one", replaced == "login=new") { "$replaced" }
    val deleted = sent("login=; Path=/; Max-Age=0")
    check("a cookie is deleted without repeating its flags", deleted == null) { "$deleted" }
    HostCookies.jar.addAll(listOf("twice=1; Path=/", "twice=2; Path=/").map { okhttp3.Cookie.parse(shop.toHttpUrl(), it)!! })
    check("of two cookies with one name in an answer the later counts", sent() == "twice=2") { "${sent()}" }
    sent("twice=; Path=/; Max-Age=0")
    val ordered = sent("place=root; Path=/", "place=list; Path=/list")
    check("the cookie of the longer path is sent first", ordered == "place=list; place=root") { "$ordered" }
    val bare = site.base.removePrefix("http://")
    check("CookieManager takes an address without http://, like Android", CookieManager.getInstance().getCookie(bare)?.contains("pre=1") == true)
    CookieManager.getInstance().setCookie("bare.invalid", "bare=1")
    check("CookieManager stores for an address without http://", CookieManager.getInstance().getCookie("http://bare.invalid/x") == "bare=1") {
        "${CookieManager.getInstance().getCookie("http://bare.invalid/x")}"
    }
    val finished = CountDownLatch(1)
    var finishedOnMain = false
    var finishedUrl: String? = null
    var titleSeen: String? = null
    val view = WebView(null)
    view.settings.javaScriptEnabled = true
    view.webViewClient =
        object : WebViewClient() {
            override fun onPageFinished(
                view: WebView,
                url: String,
            ) {
                finishedOnMain = MainThread.isCurrent()
                finishedUrl = url
                titleSeen = view.title
                finished.countDown()
            }

            override fun shouldOverrideUrlLoading(
                view: WebView,
                request: WebResourceRequest,
            ): Boolean = request.url.toString().endsWith("#next")
        }
    view.loadUrl("${site.base}/page")
    check("loadUrl reaches onPageFinished", finished.await(5, TimeUnit.SECONDS))
    check("on the main thread, with the url and title", finishedOnMain && finishedUrl == "${site.base}/page" && titleSeen == "Fixture Page") {
        "$finishedOnMain $finishedUrl $titleSeen"
    }
    val loadMessage = fake.sent.last { it["op"]?.jsonPrimitive?.content == "view.load" }
    check("the load carries the jar's cookies for the page", loadMessage["cookies"]?.jsonArray?.any { it.jsonObject["name"]?.jsonPrimitive?.content == "pre" } == true) {
        "$loadMessage"
    }
    check("cookies the page set are in CookieManager", CookieManager.getInstance().getCookie(site.base)?.contains("seen=yes") == true)
    val settingsMessage = fake.sent.last { it["op"]?.jsonPrimitive?.content == "view.settings" }
    check("settings reach the web view", settingsMessage["javaScript"]?.jsonPrimitive?.content == "true" && settingsMessage["userAgent"] == null) {
        "$settingsMessage"
    }

    val evaluated = LinkedBlockingQueue<String>()
    view.evaluateJavascript("document.title") { evaluated.put(it ?: "<null>") }
    check("evaluateJavascript gives the JSON-encoded result", evaluated.poll(5, TimeUnit.SECONDS) == "\"eval:document.title\"")

    val called = LinkedBlockingQueue<String>()
    view.addJavascriptInterface(
        object {
            @JavascriptInterface
            fun resolve(
                value: String,
                count: Int,
            ) {
                called.put("$value/$count/${Thread.currentThread().name}")
            }

            @Suppress("unused")
            fun hidden() {}
        },
        "host",
    )
    check("only annotated methods are offered to the page", waitFor { fake.interfaces[view.peerTarget()] == listOf("resolve") }) {
        "${fake.interfaces}"
    }
    fake.post(view.peerTarget(), "view.jsCall") {
        put("name", "host")
        put("method", "resolve")
        putJsonArray("args") {
            add(JsonPrimitive("pages"))
            add(JsonPrimitive(3.0))
        }
    }
    check("a call from the page runs the method on JavaBridge with converted arguments", called.poll(5, TimeUnit.SECONDS) == "pages/3/JavaBridge")

    view.loadUrl("${site.base}/navigate-away")
    check("shouldOverrideUrlLoading true cancels the navigation", waitFor { fake.decisions[77L] == false }) { "${fake.decisions}" }

    view.destroy()
    check("destroy reaches the web view", fake.sent.any { it["op"]?.jsonPrimitive?.content == "view.destroy" })

    fake.present = false
    val unavailableView = WebView(null)
    val failedLoad = CountDownLatch(2)
    unavailableView.webViewClient =
        object : WebViewClient() {
            override fun onReceivedError(
                view: WebView,
                request: WebResourceRequest,
                error: android.webkit.WebResourceError,
            ) {
                failedLoad.countDown()
            }

            override fun onPageFinished(
                view: WebView,
                url: String,
            ) {
                failedLoad.countDown()
            }
        }
    unavailableView.loadUrl("${site.base}/page")
    check("without web views a load fails instead of hanging", failedLoad.await(5, TimeUnit.SECONDS))
    fake.present = true

    site.server.stop(0)
    println(if (failures == 0) "\nALL OK ($checks checks)" else "\n$failures of $checks checks FAILED")
    exitProcess(if (failures == 0) 0 else 1)
}

/** The channel target of a WebView (tests only). */
private fun WebView.peerTarget(): Long {
    val field = WebView::class.java.getDeclaredField("peer").apply { isAccessible = true }
    return (field.get(this) as WebViewPeer).target
}
