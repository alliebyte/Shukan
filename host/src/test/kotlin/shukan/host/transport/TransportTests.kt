// SPDX-License-Identifier: MPL-2.0
package shukan.host.transport

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import com.sun.net.httpserver.HttpsConfigurator
import com.sun.net.httpserver.HttpsServer
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.ProgressListener
import eu.kanade.tachiyomi.network.newCachelessCallWithProgress
import okhttp3.CertificatePinner
import okhttp3.CookieJar
import okhttp3.Dns
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okio.BufferedSink
import shukan.host.network.HttpTransport
import shukan.host.network.JavaOnlyOrigins
import shukan.host.network.NativeFailure
import shukan.host.network.NativeHandle
import shukan.host.network.UrlSessionStage
import shukan.host.natives.Natives
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.lang.ref.Reference
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.KeyStore
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.CRC32
import java.util.zip.Deflater
import java.util.zip.GZIPOutputStream
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.concurrent.thread
import kotlin.system.exitProcess

/*
 * Tests of the URLSession transport (shukan.host.network, app/Shukan/Natives/ShukanHTTP.m) through the
 * host's real OkHttp client, against servers on 127.0.0.1 only:
 *
 *     TransportTestsKt           (needs -Dshukan.natives=<the Mac build of app/Shukan/Natives>)
 *
 * The test JVM trusts a test-only certificate (src/test/resources/transport/loopback-tls.p12) through
 * its own trust store, which URLSession does not: that is exactly "Apple's TLS refuses a host Java
 * accepts", so the fallback to Java's TLS can be checked offline. Exit code 0 means every check passed.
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

private fun <T> attempt(block: () -> T): Result<T> =
    try {
        Result.success(block())
    } catch (e: Throwable) {
        Result.failure(e)
    }

private const val KEYSTORE_PASSWORD = "transporttest"

fun main() {
    val trustStore = writeTrustStore()
    // Before anything builds an SSLContext, so the host client's default trust is this store.
    System.setProperty("javax.net.ssl.trustStore", trustStore.path)
    System.setProperty("javax.net.ssl.trustStorePassword", KEYSTORE_PASSWORD)
    System.setProperty("javax.net.ssl.trustStoreType", "PKCS12")

    HttpTransport.urlSessionRequested = true
    val native = attempt { Natives.httpAvailable() }.getOrDefault(false)
    check("the native URLSession transport is linked in (run with -Dshukan.natives)", native)
    if (!native) exitProcess(1)

    policyChecks()
    Fixture().use { site ->
        val helper = NetworkHelper()
        val client = helper.client
        exchangeChecks(site, client, helper)
        followUpChecks(site, client)
        interceptorChecks(site, client)
        compressionChecks(site, client)
        timeoutAndCancelChecks(site, client)
        lifetimeChecks(site, client)
        memoryChecks(site, client)
        spoolChecks(site, client)
        javaPathChecks(site, client)
        overrideChecks(site, client)
        tlsChecks(site, client)
        failureChecks(client)
        switchChecks(site, client)
        abandon(site, client)
        cleanupChecks()
    }
    println("\n$checks checks, $failures failed")
    exitProcess(if (failures == 0) 0 else 1)
}

private fun writeTrustStore(): File {
    val keys = KeyStore.getInstance("PKCS12")
    keys.load(object {}.javaClass.getResourceAsStream("/transport/loopback-tls.p12"), KEYSTORE_PASSWORD.toCharArray())
    val trust = KeyStore.getInstance("PKCS12")
    trust.load(null, null)
    trust.setCertificateEntry("loopback", keys.getCertificate("loopback"))
    val file = File.createTempFile("transport-trust", ".p12").apply { deleteOnExit() }
    file.outputStream().use { trust.store(it, KEYSTORE_PASSWORD.toCharArray()) }
    return file
}

private fun counted(block: () -> Unit): Pair<Long, Long> {
    val sessions = HttpTransport.urlSessionExchanges.get()
    val fallbacks = HttpTransport.javaFallbacks.get()
    block()
    return (HttpTransport.urlSessionExchanges.get() - sessions) to (HttpTransport.javaFallbacks.get() - fallbacks)
}

private fun Response.text(): String = use { it.body.string() }

private fun policyChecks() {
    println("policy")
    fun failure(code: Long, sent: Long = 0, response: Boolean = false) = NativeFailure(code, Natives.HTTP_DOMAIN_URL, sent, response)
    fun retry(failure: NativeFailure, method: String = "GET") = UrlSessionStage.mayRetryWithJava(failure, method)
    check("a refused TLS handshake before anything was sent may go to Java", retry(failure(-1200)))
    check("an untrusted certificate before anything was sent may go to Java (Java applies its own trust)", (-1204L..-1201L).all { retry(failure(it)) })
    check("App Transport Security refusing cleartext may go to Java", retry(failure(-1022)))
    check("for GET, HEAD and OPTIONS only", listOf("GET", "HEAD", "OPTIONS").all { retry(failure(-1202), it) } &&
        listOf("POST", "PUT", "PATCH", "DELETE", "PROPFIND").none { retry(failure(-1202), it) })
    check("not once a body byte was sent", !retry(failure(-1200, sent = 1)))
    check("not once a response head arrived", !retry(failure(-1202, response = true)))
    check("not for timeouts, lost connections, DNS or connect failures", listOf(-1001L, -1005L, -1003L, -1004L, -999L).none { retry(failure(it)) })
    check("not for client-certificate requests or other domains", !retry(failure(-1206)) && !retry(NativeFailure(-1200, Natives.HTTP_DOMAIN_POSIX, 0, false)))
    val behind = NativeFailure(UrlSessionStage.ERROR_SPOOL_LIMIT, Natives.HTTP_DOMAIN_SHUKAN, 0, true).toException()
    check("a storage limit is a distinct IOException", behind !is InterruptedIOException && behind.message?.contains("storage limit") == true) { behind.toString() }

    check("URLSession errors become the exceptions the bridge's network kinds expect",
        failure(-1001).toException() is SocketTimeoutException &&
            failure(-1003).toException() is UnknownHostException &&
            failure(-1004).toException() is ConnectException &&
            failure(-1200).toException() is SSLHandshakeException &&
            failure(-1202).toException() is SSLPeerUnverifiedException &&
            failure(-999).toException().message == "Canceled")
    check("an error message names the code only", failure(-1202).toException().message == "certificate not trusted (URLSession error -1202)")

    val cookies = UrlSessionStage.splitSetCookie("a=1; Expires=Wed, 21 Oct 2037 07:28:00 GMT; Path=/, b=2; Max-Age=60, c=\"x y\"; HttpOnly")
    check("joined Set-Cookie fields are split back without breaking Expires dates", cookies == listOf("a=1; Expires=Wed, 21 Oct 2037 07:28:00 GMT; Path=/", "b=2; Max-Age=60", "c=\"x y\"; HttpOnly")) { cookies.toString() }
    val quotedCookie = """a="x, y=2"; Path=/, b=3"""
    check("a quoted comma and equals stay within one cookie",
        UrlSessionStage.splitSetCookie(quotedCookie) == listOf("""a="x, y=2"; Path=/""", "b=3"))
    val decoded = UrlSessionStage.responseHeaders(arrayOf("Content-Encoding", "gzip", "Content-Length", "10", "X-A", "1"))
    check("a body URLSession decoded loses its encoding and length headers", decoded["Content-Encoding"] == null && decoded["Content-Length"] == null && decoded["X-A"] == "1")
    val kept = UrlSessionStage.responseHeaders(arrayOf("Content-Encoding", "zstd", "Content-Length", "10"))
    check("an encoding URLSession does not decode is left as it is", kept["Content-Encoding"] == "zstd" && kept["Content-Length"] == "10")

    val utf8 = UrlSessionStage.responseHeaders(arrayOf("X-Latin", "caf\u00C3\u00A9", "X-Plain", "a", "X-Wide", "\u65E5"))
    check("header bytes are read as UTF-8, as OkHttp does", utf8.toMultimap() == mapOf("x-latin" to listOf("caf\u00E9"), "x-plain" to listOf("a"), "x-wide" to listOf("\u65E5"))) { "$utf8" }
    fun carries(builder: Request.Builder.() -> Unit) = UrlSessionStage.urlSessionCanCarry(Request.Builder().url("https://example.test/").apply(builder).build())
    check("plain requests are carried by URLSession", carries {})
    check("bodyless OPTIONS is eligible but adding a body keeps it on Java",
        carries { method("OPTIONS", null) } && !carries { method("OPTIONS", "data".toRequestBody()) })
    check("requests with Authorization (reserved by URLSession) are left to Java", !carries { header("Authorization", "Bearer x") })
    check("Upgrade and Expect requests are left to Java", !carries { header("Upgrade", "websocket") } && !carries { header("Expect", "100-continue") })
    check("a Host header naming another host is left to Java; the URL's own host is fine", !carries { header("Host", "other.test") } && carries { header("Host", "example.test") })
    check("a repeated request field (two Cookie lines) is left to Java", !carries { addHeader("Cookie", "a=1").addHeader("Cookie", "b=2") } && carries { addHeader("Cookie", "a=1; b=2") })
}

private fun exchangeChecks(
    site: Fixture,
    client: OkHttpClient,
    helper: NetworkHelper,
) {
    println("exchanges")
    var hello: Response? = null
    val (sessions, _) = counted { hello = client.newCall(Request.Builder().url("${site.http}/hello").build()).execute() }
    val response = hello!!
    check("a GET goes through URLSession", sessions == 1L) { "$sessions" }
    check("status, header and body arrive", response.code == 200 && response.header("X-Hello") == "world" && response.text() == "hello") { response.toString() }
    check("the server saw OkHttp's headers (User-Agent from the host's interceptor, Accept-Encoding from BridgeInterceptor)",
        site.last("/hello")?.let { it.userAgent?.startsWith("Mozilla/5.0") == true && it.acceptEncoding == "gzip" } == true) { site.last("/hello").toString() }

    val multi = client.newCall(Request.Builder().url("${site.http}/multi").build()).execute()
    check("a repeated response header arrives joined, as one list value", multi.headers("X-Multi").joinToString("|") == "one, two") { multi.headers.toString() }
    multi.close()

    client.newCall(Request.Builder().url("${site.http}/set-cookies").build()).execute().close()
    val jarCookies = helper.cookieJar.loadForRequest(okhttp3.HttpUrl.Builder().scheme("http").host("127.0.0.1").port(site.httpPort).build())
    check("two Set-Cookie fields (one with an Expires date) both reach OkHttp's cookie jar",
        jarCookies.map { it.name }.sorted() == listOf("first", "second")) { jarCookies.toString() }
    client.newCall(Request.Builder().url("${site.http}/hello").build()).execute().close()
    val sent = site.last("/hello")?.cookie
    check("and OkHttp sends them back (no URLSession cookie storage involved)", sent != null && "first=1" in sent && "second=2" in sent) { sent.toString() }

    val (redirectSessions, _) = counted {
        val redirected = client.newCall(Request.Builder().url("${site.http}/redirect").build()).execute()
        check("OkHttp follows a redirect URLSession handed back unfollowed",
            redirected.code == 200 && redirected.priorResponse?.code == 302 && redirected.text() == "hello") { redirected.toString() }
    }
    check("each redirect hop is its own URLSession exchange", redirectSessions == 2L) { "$redirectSessions" }

    val (writeSessions, _) = counted {
        val posted = client.newCall(Request.Builder().url("${site.http}/echo").post("a=1&b=2".toRequestBody("application/x-www-form-urlencoded".toMediaType())).build()).execute()
        val postedText = posted.text()
        check("POST sends its body and content type", postedText == "POST application/x-www-form-urlencoded; charset=utf-8 7 a=1&b=2") { postedText }
        for (method in listOf("PUT", "PATCH", "DELETE")) {
            val answer = client.newCall(Request.Builder().url("${site.http}/echo").method(method, "{\"k\":1}".toRequestBody("application/json".toMediaType())).build()).execute().text()
            check("$method sends its body", answer == "$method application/json; charset=utf-8 7 {\"k\":1}") { answer }
        }
        val deleted = client.newCall(Request.Builder().url("${site.http}/echo").delete().build()).execute().text()
        check("DELETE without a body", deleted.startsWith("DELETE ") && deleted.endsWith(" 0 ")) { deleted }

        val temporary = client.newCall(Request.Builder().url("${site.http}/redirect-307").post("keep".toRequestBody("text/plain".toMediaType())).build()).execute()
        check("a 307 redirect of a POST is repeated with its body by OkHttp", temporary.text() == "POST text/plain; charset=utf-8 4 keep")
    }
    check("all writes stay on Java even after the origin answered over URLSession", writeSessions == 0L)

    val head = client.newCall(Request.Builder().url("${site.http}/hello").head().build()).execute()
    check("HEAD has the headers and an empty body", head.code == 200 && head.header("X-Hello") == "world" && head.body.contentLength() == 0L && head.text() == "")
    val empty = client.newCall(Request.Builder().url("${site.http}/no-content").build()).execute()
    check("204 has an empty body", empty.code == 204 && empty.text() == "")
    val missing = client.newCall(Request.Builder().url("${site.http}/missing").build()).execute()
    check("an error status is a response, not an exception", missing.code == 404 && missing.message == "Not Found" && missing.text() == "not found")

    val emoji = client.newCall(Request.Builder().url("${site.http}/echo-query?q=%F0%9F%8E%8C%20%E9%80%B1").build()).execute().text()
    check("a percent-encoded query reaches the server byte for byte", emoji == "q=%F0%9F%8E%8C%20%E9%80%B1") { emoji }
    // OkHttp leaves these as they are; URLWithString would encode them.
    val asWritten = "a[]=1&a[]=2&b=%5B"
    val plain = client.newCall(Request.Builder().url("${site.http}/echo-query?$asWritten").build()).execute().use { it.body.string() }
    check("a query with brackets is sent as written", plain == asWritten) { plain }
}

private fun followUpChecks(site: Fixture, client: OkHttpClient) {
    println("follow-ups")
    val unencoded = client.newCall(Request.Builder().url("${site.http}/redirect-utf8").build()).execute().use { it.body.string() }
    check("a redirect to an address with unencoded characters goes there", unencoded == "caf%C3%A9") { unencoded }
    val redirect = client.newCall(Request.Builder().url("${site.http}/redirect-cookie").build()).execute()
    check("OkHttp saves a redirect cookie before sending the next hop",
        redirect.priorResponse?.code == 302 && redirect.text() == "hello" &&
            site.last("/hello")?.cookie?.contains("redirect=3") == true)

    val challenge = attempt {
        client.newCall(Request.Builder().url("${site.http}/challenge").build()).execute().use {
            Triple(it.code, it.header("WWW-Authenticate"), it.body.string())
        }
    }
    check("a Basic challenge without configured credentials returns its status, header and body",
        challenge.getOrNull() == Triple(401, "Basic realm=fixture", "login required")) { challenge.toString() }

    // This origin has already answered over URLSession. A server that reads a write and drops its
    // connection leaves the client with no response head, although the server saw the request.
    val drop = Request.Builder().url("${site.http}/drop-after-write").post("login".toRequestBody()).build()
    val noRetries = client.newBuilder().retryOnConnectionFailure(false).build()
    val sends = counted {
        val result = attempt { noRetries.newCall(drop).execute().use { it.body.string() } }
        check("a failed POST with retries off surfaces the failure and the server sees one write",
            result.exceptionOrNull() is IOException && site.count("/drop-after-write") == 1) {
            "$result; server saw ${site.count("/drop-after-write")}"
        }
    }
    check("no native send or fallback occurs after the failed POST", sends == (0L to 0L))
}

private fun interceptorChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("interceptors")
    val application = AtomicInteger()
    val derived =
        client
            .newBuilder()
            .addInterceptor(Interceptor { chain ->
                application.incrementAndGet()
                chain.proceed(chain.request().newBuilder().header("X-App", "yes").build())
            })
            .build()
    val (sessions, _) = counted {
        val response = derived.newCall(Request.Builder().url("${site.http}/redirect").build()).execute()
        check("a derived client's application interceptor runs once per call and changes the request",
            application.get() == 1 && site.last("/hello")?.app == "yes" && response.text() == "hello")
    }
    check("the derived client still uses URLSession, one exchange per hop", sessions == 2L) { "$sessions" }

    // Network interceptors may look at chain.connection(), which only Java's transport has: a client with
    // any network interceptor keeps OkHttp's own, unchanged chain, for every request.
    val network = CopyOnWriteArrayList<String>()
    val connections = CopyOnWriteArrayList<Boolean>()
    val withNetwork =
        client
            .newBuilder()
            .addNetworkInterceptor(Interceptor { chain ->
                network += chain.request().url.encodedPath
                connections += chain.connection() != null
                val response = chain.proceed(chain.request().newBuilder().header("X-Net", "yes").build())
                response.newBuilder().header("X-Seen-By-Network", "yes").build()
            })
            .build()
    val viaNetwork = counted {
        val response = withNetwork.newCall(Request.Builder().url("${site.http}/redirect").build()).execute()
        check("a network interceptor runs on every hop and can change the request and the response",
            network == listOf("/redirect", "/hello") && site.last("/hello")?.net == "yes" && response.header("X-Seen-By-Network") == "yes") { network.toString() }
        response.close()
        withNetwork.newCall(Request.Builder().url("${site.http}/hello").header("Authorization", "Bearer token").build()).execute().close()
    }
    check("it always sees Java's open connection, an Authorization request included", connections.size == 3 && connections.all { it }) { connections.toString() }
    check("(a client with network interceptors is sent by Java)", viaNetwork == (0L to 0L)) { viaNetwork.toString() }

    val completed = mutableListOf<Pair<Long, Long>>()
    val progress = object : ProgressListener {
        override fun update(bytesRead: Long, contentLength: Long, done: Boolean) {
            if (done) completed += bytesRead to contentLength
        }
    }
    val image = Request.Builder().url("${site.http}/hello").build()
    val progressRoute = counted {
        check("an eligible image with host progress arrives intact",
            client.newCachelessCallWithProgress(image, progress).execute().text() == "hello")
    }
    check("the host-owned progress callback permits a native exchange", progressRoute == (1L to 0L))
    check("the host progress callback reports the native body once", completed == listOf(5L to 5L))

    completed.clear()
    val authImage = image.newBuilder().header("Authorization", "Bearer token").build()
    val fallbackRoute = counted {
        check("host progress still works on an ineligible image",
            client.newCachelessCallWithProgress(authImage, progress).execute().text() == "hello")
    }
    check("the ineligible image uses Java and its progress callback runs once",
        fallbackRoute == (0L to 0L) && completed == listOf(5L to 5L))
}

private fun compressionChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("compression")
    val gzip = client.newCall(Request.Builder().url("${site.http}/gzip").build()).execute()
    val gzipText = gzip.text()
    check("a gzip body arrives decoded, without Content-Encoding or a stale length",
        gzipText == Fixture.TEXT && gzip.header("Content-Encoding") == null && gzip.body.contentLength() == -1L) { "${gzip.headers} ${gzipText.take(40)}" }
    val deflate = client.newCall(Request.Builder().url("${site.http}/deflate").header("X-Want", "deflate").build()).execute()
    check("a deflate body arrives decoded", deflate.text() == Fixture.TEXT && deflate.header("Content-Encoding") == null)
    val (sessions, _) = counted {
        val raw = client.newCall(Request.Builder().url("${site.http}/gzip").header("Accept-Encoding", "gzip").build()).execute()
        val bytes = raw.use { it.body.bytes() }
        check("a caller asking for gzip itself gets the encoded bytes, as with OkHttp",
            raw.header("Content-Encoding") == "gzip" && bytes.size >= 2 && bytes[0] == 0x1f.toByte() && bytes[1] == 0x8b.toByte())
    }
    check("(that call is sent by Java)", sessions == 0L) { "$sessions" }
    val asking = client.newBuilder().addInterceptor(Interceptor { it.proceed(it.request().newBuilder().header("Accept-Encoding", "gzip").build()) }).build()
    val viaInterceptor = counted {
        val raw = asking.newCall(Request.Builder().url("${site.http}/gzip").build()).execute()
        val bytes = raw.use { it.body.bytes() }
        check("an application interceptor asking for gzip gets the encoded bytes too",
            raw.header("Content-Encoding") == "gzip" && bytes.size >= 2 && bytes[0] == 0x1f.toByte() && bytes[1] == 0x8b.toByte()) { raw.headers.toString() }
    }
    check("(sent by Java as well)", viaInterceptor == (0L to 0L)) { viaInterceptor.toString() }
}

private fun timeoutAndCancelChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("timeouts and cancelling")
    val impatient = client.newBuilder().readTimeout(400, TimeUnit.MILLISECONDS).build()
    var started = System.nanoTime()
    val timedOut = attempt { impatient.newCall(Request.Builder().url("${site.http}/stall-head").build()).execute() }
    var tookMs = (System.nanoTime() - started) / 1_000_000
    check("a server that never answers times out after the read timeout ($tookMs ms)", timedOut.exceptionOrNull() is SocketTimeoutException && tookMs < 2500) { timedOut.toString() }

    val call = client.newCall(Request.Builder().url("${site.http}/stall-head").build())
    thread {
        Thread.sleep(200)
        call.cancel()
    }
    started = System.nanoTime()
    val cancelled = attempt { call.execute() }
    tookMs = (System.nanoTime() - started) / 1_000_000
    check("cancelling a call waiting for the head stops it at once ($tookMs ms)", cancelled.exceptionOrNull() is IOException && tookMs < 1500) { cancelled.toString() }

    val early = client.newCall(Request.Builder().url("${site.http}/hello").build())
    early.cancel()
    val (sessions, _) = counted { check("a call cancelled before it starts fails", attempt { early.execute() }.isFailure) }
    check("and never reaches URLSession", sessions == 0L)

    val streaming = client.newCall(Request.Builder().url("${site.http}/stall-body").build())
    val response = streaming.execute()
    val source = response.body.source()
    val first = attempt { source.require(1024); source.readByteArray(1024) }
    check("the first part of a slow body arrives", first.getOrNull()?.size == 1024) { first.toString() }
    thread {
        Thread.sleep(200)
        streaming.cancel()
    }
    started = System.nanoTime()
    val rest = attempt { source.readByteArray() }
    tookMs = (System.nanoTime() - started) / 1_000_000
    check("cancelling while the body is read stops the read at once ($tookMs ms)", rest.exceptionOrNull() is IOException && tookMs < 1500) { rest.toString() }
    response.close()

    // host.cancel while an extension reads a body: the bridge call's state is cancelled, which (after the
    // head) no longer reaches the OkHttp call, so the body read must notice the bridge call itself.
    val bridgeCall = shukan.host.bridge.CallState()
    shukan.host.bridge.CallState.current.set(bridgeCall)
    try {
        val reading = client.newCall(Request.Builder().url("${site.http}/stall-body").build()).execute()
        reading.body.source().require(1024)
        thread {
            Thread.sleep(200)
            bridgeCall.cancel()
        }
        started = System.nanoTime()
        val stopped = attempt { reading.body.source().readByteArray() }
        tookMs = (System.nanoTime() - started) / 1_000_000
        check("host.cancel while a body is read stops the read at once ($tookMs ms)", stopped.exceptionOrNull() is IOException && tookMs < 1500) { stopped.toString() }
        reading.close()
    } finally {
        shukan.host.bridge.CallState.current.remove()
    }

    val slowBody = client.newBuilder().readTimeout(400, TimeUnit.MILLISECONDS).build()
    val stalled = slowBody.newCall(Request.Builder().url("${site.http}/stall-body").build()).execute()
    started = System.nanoTime()
    val idle = attempt { stalled.body.bytes() }
    tookMs = (System.nanoTime() - started) / 1_000_000
    check("a body that stops arriving times out after the read timeout ($tookMs ms)", idle.exceptionOrNull() is SocketTimeoutException && tookMs < 2500) { idle.toString() }
    stalled.close()

    // OkHttp's call timeout stops at the response head when no Java connection is open; the stage keeps it
    // running over the body.
    val total = client.newBuilder().callTimeout(500, TimeUnit.MILLISECONDS).build()
    val trickling = counted {
        val response = total.newCall(Request.Builder().url("${site.http}/trickle").build()).execute()
        started = System.nanoTime()
        val drained = attempt { response.body.bytes() }
        tookMs = (System.nanoTime() - started) / 1_000_000
        check("a body that trickles in past the call timeout fails as a timeout ($tookMs ms)",
            drained.exceptionOrNull() is InterruptedIOException && tookMs < 1500) { drained.toString() }
        response.close()
    }
    check("(over URLSession)", trickling.first == 1L) { trickling.toString() }
    started = System.nanoTime()
    val headLate = attempt { total.newCall(Request.Builder().url("${site.http}/stall-head").build()).execute() }
    tookMs = (System.nanoTime() - started) / 1_000_000
    check("a head that never comes fails at the call timeout ($tookMs ms)", headLate.exceptionOrNull() is InterruptedIOException && tookMs < 1500) { headLate.toString() }

    // Many calls cancelled at random points, to shake out races between the native callbacks and closing.
    val racers =
        (1..24).map { index ->
            thread {
                val racing = client.newCall(Request.Builder().url("${site.http}/${if (index % 2 == 0) "stall-body" else "big"}").build())
                thread {
                    Thread.sleep((index * 7L) % 120)
                    racing.cancel()
                }
                attempt { racing.execute().use { it.body.bytes() } }
            }
        }
    racers.forEach { it.join(20_000) }
    check("racing cancellations finish", racers.none { it.isAlive })
}

/** A response held open and never read still ends its transfer when its call is cancelled. */
private fun lifetimeChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("bodies nobody reads")
    fun live() = Natives.httpStats()[0]

    fun settles(baseline: Long): Long {
        val until = System.currentTimeMillis() + 2000
        while (live() > baseline && System.currentTimeMillis() < until) Thread.sleep(20)
        return live()
    }
    settles(0)
    val baseline = live()
    val call = client.newCall(Request.Builder().url("${site.http}/stall-body").build())
    val held = call.execute()
    check("an open body keeps its exchange", live() == baseline + 1) { "${live()} vs $baseline" }
    val started = System.nanoTime()
    call.cancel()
    val after = settles(baseline)
    val tookMs = (System.nanoTime() - started) / 1_000_000
    check("cancelling its call, without a read, ends the transfer ($tookMs ms)", after == baseline && tookMs < 1000) { "$after vs $baseline" }
    val late = attempt { held.body.bytes() }
    check("and a later read fails as cancelled", late.exceptionOrNull()?.message == "Canceled") { late.toString() }
    held.close()

    // Model the watcher closing the handle between a failed body read and error lookup.
    val raw = Natives.httpStart("${site.http}/stall-body", "GET", emptyArray(), 1000)
    check("a native handle can be opened for the stop-reason check", raw != 0L)
    if (raw != 0L) {
        val handle = NativeHandle(raw, client.newCall(Request.Builder().url(site.http).build()), null, 0)
        val stopped = IOException("Canceled")
        handle.stop(stopped)
        check("error lookup after watcher closure keeps the stop reason", attempt { handle.failure() }.exceptionOrNull() === stopped)
    }

    val bridgeCall = shukan.host.bridge.CallState()
    shukan.host.bridge.CallState.current.set(bridgeCall)
    val heldByBridge =
        try {
            client.newCall(Request.Builder().url("${site.http}/stall-body").build()).execute()
        } finally {
            shukan.host.bridge.CallState.current.remove()
        }
    check("(a second open body)", live() == baseline + 1)
    bridgeCall.cancel()
    check("host.cancel, without a read, ends its transfer too", settles(baseline) == baseline) { "${live()} vs $baseline" }
    heldByBridge.close()

    val total = client.newBuilder().callTimeout(400, TimeUnit.MILLISECONDS).build()
    val timed = total.newCall(Request.Builder().url("${site.http}/stall-body").build()).execute()
    Thread.sleep(400)
    check("and so does the call timeout running out", settles(baseline) == baseline) { "${live()} vs $baseline" }
    timed.close()
}

private fun memoryChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("memory")
    Natives.httpStats() // resets the high-water marks
    // Test streaming beyond the buffer cap with delivery a reader can keep up with even on OpenJ9.
    // At loopback line rate the unpaced fixture can legitimately hit the unread-backlog cap.
    val response = client.newCall(Request.Builder().url("${site.http}/paced").build()).execute()
    val crc = CRC32()
    var total = 0L
    val buffer = ByteArray(64 * 1024)
    response.body.byteStream().use { stream ->
        while (true) {
            val count = stream.read(buffer)
            if (count < 0) break
            crc.update(buffer, 0, count)
            total += count
        }
    }
    check("a ${Fixture.BIG / (1024 * 1024)} MiB body arrives whole and in order", total == Fixture.BIG.toLong() && crc.value == Fixture.bigCrc) { "$total" }

    // One reader lags behind the server and one does not start until the server has finished.
    // Check order as well as length, and keep making independent requests during both downloads.
    fun readBigBody(response: Response, delayMillis: Long = 0): Pair<Long, Long> = response.use {
        val body = it.body.source()
        val chunk = ByteArray(64 * 1024)
        val checksum = CRC32()
        var length = 0L
        while (true) {
            val bytes = if (body.request(chunk.size.toLong())) {
                body.readFully(chunk)
                chunk
            } else {
                body.readByteArray()
            }
            if (bytes.isEmpty()) break
            checksum.update(bytes)
            length += bytes.size
            if (delayMillis > 0) Thread.sleep(delayMillis)
        }
        length to checksum.value
    }

    val expected = Fixture.BIG.toLong() to Fixture.bigCrc
    Natives.httpStats() // Reset the native high-water marks.
    val unread = client.newCall(Request.Builder().url("${site.http}/big").build()).execute()
    var slowResult: Result<Pair<Long, Long>>? = null
    val slow = thread {
        slowResult = attempt {
            readBigBody(client.newCall(Request.Builder().url("${site.http}/paced").build()).execute(), 20)
        }
    }
    var slowest = 0L
    var quick = 0
    val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(3500)
    while (System.nanoTime() < until) {
        val started = System.nanoTime()
        val ok = attempt { client.newCall(Request.Builder().url("${site.http}/hello").build()).execute().text() }.getOrNull() == "hello"
        slowest = maxOf(slowest, (System.nanoTime() - started) / 1_000_000)
        if (ok) quick++
        Thread.sleep(25)
    }
    check("quick requests keep being answered next to a slow and an idle large body ($quick, slowest $slowest ms)", quick > 40 && slowest < 1000) { "$quick $slowest" }
    val late = attempt { readBigBody(unread) }
    check("the late reader gets the entire body in order", late.getOrNull() == expected) { late.toString() }
    slow.join(30_000)
    if (slow.isAlive) slow.interrupt()
    check("the slow reader gets the entire body in order", !slow.isAlive && slowResult?.getOrNull() == expected) { slowResult.toString() }
    val stats = Natives.httpStats()
    check("native queued memory stayed within 1 MiB per exchange (${stats[1]} bytes)",
        stats[1] in 1..MIB && stats[2] > 0)
    check("both exchanges spilled to disk, then released it (peak ${stats[5]} bytes)",
        stats[4] == 0L && stats[5] > Fixture.BIG)
}

private const val MIB = 1024L * 1024

private fun untilStats(predicate: (LongArray) -> Boolean): LongArray {
    val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(30)
    var stats = Natives.httpStats()
    while (!predicate(stats) && System.nanoTime() < until) {
        Thread.sleep(10)
        stats = Natives.httpStats()
    }
    return stats
}

private fun spoolChecks(site: Fixture, client: OkHttpClient) {
    println("temporary storage")
    val limitBefore = Natives.httpStats()[3]
    val overflow = client.newCall(Request.Builder().url("${site.http}/spool?bytes=${130 * MIB}").build()).execute()
    val exceeded = untilStats { it[3] > limitBefore }
    val failure = attempt { overflow.use { it.body.source().readByte() } }.exceptionOrNull()
    check("an idle response exceeding the 128 MiB file limit fails and frees its reservation",
        exceeded[3] == limitBefore + 1 && exceeded[4] == 0L &&
            failure?.message?.contains("storage limit") == true) { "${exceeded.contentToString()} $failure" }

    val held = Request.Builder().url("${site.http}/spool?bytes=${110 * MIB}").build()
    client.newCall(held).execute().use {
        client.newCall(held).execute().use {
            val ready = untilStats { it[4] >= 218 * MIB }
            check("two idle files hold just under the 256 MiB process limit",
                ready[4] >= 218 * MIB) { ready.contentToString() }
            val third = client.newCall(Request.Builder().url("${site.http}/spool?bytes=${64 * MIB}").build()).execute()
            val totalExceeded = untilStats { it[3] > exceeded[3] }
            val simultaneousFailure = attempt { third.use { it.body.source().readByte() } }.exceptionOrNull()
            check("the 256 MiB limit fails the third exchange and preserves both existing files",
                totalExceeded[3] == exceeded[3] + 1 && totalExceeded[4] in (218 * MIB)..(220 * MIB) &&
                    simultaneousFailure?.message?.contains("storage limit") == true) {
                "${totalExceeded.contentToString()} $simultaneousFailure"
            }
        }
    }
    check("closing unread bodies releases both files", Natives.httpStats()[4] == 0L)

    val request = Request.Builder().url("${site.http}/spool?bytes=${8 * MIB}&stall").build()
    val call = client.newCall(request)
    call.execute().use { response ->
        check("an active transfer has spilled to disk", untilStats { it[4] >= 7 * MIB }[4] >= 7 * MIB)
        call.cancel()
        val cleared = untilStats { it[4] == 0L }
        val cancelled = attempt { response.body.source().readByte() }.exceptionOrNull()
        check("cancellation of an unread body closes the file and a later read fails",
            cleared[4] == 0L && cancelled?.message == "Canceled") { "${cleared.contentToString()} $cancelled" }
    }
    val timed = client.newBuilder().callTimeout(2, TimeUnit.SECONDS).build()
    timed.newCall(request).execute().use { response ->
        check("a call with a deadline spills before it times out", untilStats { it[4] >= 7 * MIB }[4] >= 7 * MIB)
        val cleared = untilStats { it[4] == 0L }
        val timedOut = attempt { response.body.source().readByte() }.exceptionOrNull()
        check("the whole-call timeout closes the unread file and survives until the next read",
            cleared[4] == 0L && timedOut is InterruptedIOException) { "${cleared.contentToString()} $timedOut" }
    }
}

private fun javaPathChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("calls Java sends")
    val customDns = client.newBuilder().dns(Dns { listOf(InetAddress.getByName("127.0.0.1")) }).build()
    var (sessions, _) = counted { check("a client with its own DNS works", customDns.newCall(Request.Builder().url("${site.http}/hello").build()).execute().text() == "hello") }
    check("and is sent by Java (its DNS only means something to Java's sockets)", sessions == 0L)

    val http1 = client.newBuilder().protocols(listOf(okhttp3.Protocol.HTTP_1_1)).build()
    sessions = counted { http1.newCall(Request.Builder().url("${site.http}/hello").build()).execute().close() }.first
    check("a client with its own protocol list is sent by Java", sessions == 0L)

    val oneShot =
        object : RequestBody() {
            override fun contentType() = "text/plain".toMediaType()

            override fun isOneShot() = true

            override fun writeTo(sink: BufferedSink) {
                sink.writeUtf8("once")
            }
        }
    sessions = counted {
        val answer = client.newCall(Request.Builder().url("${site.http}/echo").post(oneShot).build()).execute().text()
        check("a one-shot body is sent", answer == "POST text/plain 4 once") { answer }
    }.first
    check("by Java, since it could not be sent again after a refused handshake", sessions == 0L)

    val large = ByteArray(8 * 1024 * 1024 + 1024) { (it % 251).toByte() }
    sessions = counted {
        val answer = client.newCall(Request.Builder().url("${site.http}/echo-size").post(large.toRequestBody("application/octet-stream".toMediaType())).build()).execute().text()
        check("a body over 8 MiB is sent whole", answer == large.size.toString()) { answer }
    }.first
    check("by Java, streaming", sessions == 0L)

    val bearer = client.newCall(Request.Builder().url("${site.http}/hello").header("Authorization", "Bearer token").build())
    sessions = counted { bearer.execute().close() }.first
    check("a request with Authorization is sent by Java and the header arrives", sessions == 0L && site.last("/hello")?.authorization == "Bearer token")
    val customAuth = client.newBuilder().authenticator { _, _ -> null }.build()
    val customProxyAuth = client.newBuilder().proxyAuthenticator { _, _ -> null }.build()
    val explicitDirect = client.newBuilder().proxy(java.net.Proxy.NO_PROXY).build()
    for (custom in listOf(customAuth, customProxyAuth, explicitDirect)) {
        val routes = counted {
            check("an authentication or proxy override still gets the expected response",
                custom.newCall(Request.Builder().url("${site.http}/hello").build()).execute().text() == "hello")
        }
        check("the client with the override uses Java", routes == (0L to 0L))
    }

}

/** Settings an interceptor changes on the chain itself (chain.withX) only mean something to Java's transport. */
private fun overrideChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("chain overrides")
    JavaOnlyOrigins.clear()
    val bogusPin = CertificatePinner.Builder().add("127.0.0.1", "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=").build()
    val pinning = client.newBuilder().addInterceptor(Interceptor { it.withCertificatePinner(bogusPin).proceed(it.request()) }).build()
    val pinned = counted {
        val refused = attempt { pinning.newCall(Request.Builder().url("${site.https}/hello").build()).execute().close() }
        check("a pin set on the chain by an interceptor is enforced (the wrong pin is refused)", refused.exceptionOrNull() is SSLPeerUnverifiedException) { refused.toString() }
    }
    check("(Java sent it; URLSession was never asked)", pinned == (0L to 0L)) { pinned.toString() }

    val lookups = AtomicInteger()
    // A name only this DNS knows (OkHttp does not ask a DNS about IP literals).
    val counting = Dns { _ -> lookups.incrementAndGet(); listOf(InetAddress.getByName("127.0.0.1")) }
    val resolving = client.newBuilder().addInterceptor(Interceptor { it.withDns(counting).proceed(it.request()) }).build()
    val resolved = counted {
        val answer = attempt { resolving.newCall(Request.Builder().url("http://transport.test:${site.httpPort}/hello").build()).execute().text() }
        check("a DNS set on the chain by an interceptor resolves the request's host", answer.getOrNull() == "hello" && lookups.get() >= 1) { "$answer ${lookups.get()}" }
    }
    check("(Java sent it; URLSession was never asked)", resolved == (0L to 0L)) { resolved.toString() }

    val cookies = client.newBuilder().cookieJar(CookieJar.NO_COOKIES).addInterceptor(Interceptor {
        it.proceed(it.request().newBuilder().addHeader("Cookie", "a=1").addHeader("Cookie", "b=2").build())
    }).build()
    val repeated = counted { cookies.newCall(Request.Builder().url("${site.http}/hello").build()).execute().close() }
    check("two Cookie lines reach the server as two lines, not comma-joined", site.last("/hello")?.cookie == "a=1; b=2") { site.last("/hello").toString() }
    check("(Java sent them)", repeated == (0L to 0L)) { repeated.toString() }
}

private fun tlsChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("TLS")
    JavaOnlyOrigins.clear()
    var (sessions, fallbacks) = counted {
        val answer = attempt { client.newCall(Request.Builder().url("${site.https}/hello").build()).execute().text() }
        check("a host URLSession's trust refuses but Java's trust accepts is reached over Java's TLS", answer.getOrNull() == "hello") { answer.toString() }
    }
    check("(URLSession tried once, then Java)", sessions == 1L && fallbacks == 1L) { "$sessions $fallbacks" }
    val again = counted { client.newCall(Request.Builder().url("${site.https}/hello").build()).execute().close() }
    check("later requests to that host go straight to Java", again == (0L to 0L)) { again.toString() }

    JavaOnlyOrigins.clear()
    val posted = counted {
        val answer = client.newCall(Request.Builder().url("${site.https}/echo").post("again".toRequestBody("text/plain".toMediaType())).build()).execute().text()
        check("a POST to a host that never answered over URLSession is sent by Java, with its body", answer == "POST text/plain; charset=utf-8 5 again") { answer }
    }
    check("(straight away: URLSession never had it, nothing was resent, the server saw it once)", posted == (0L to 0L) && site.count("/echo-https") == 1) { "$posted ${site.count("/echo-https")}" }

    val garbage = attempt { client.newCall(Request.Builder().url("https://127.0.0.1:${site.notTlsPort}/").build()).execute() }
    check("a server that does not speak TLS fails as an SSLException (network kind tls)", garbage.exceptionOrNull() is SSLException) { garbage.toString() }
}

private fun failureChecks(client: OkHttpClient) {
    println("failures")
    val closed = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
    val (sessions, fallbacks) = counted {
        val refused = attempt { client.newCall(Request.Builder().url("http://127.0.0.1:$closed/").build()).execute() }
        check("a refused connection is a ConnectException (network kind connect)", refused.exceptionOrNull() is ConnectException) { refused.toString() }
    }
    check("(URLSession reported it; nothing was retried by Java)", sessions == 1L && fallbacks == 0L) { "$sessions $fallbacks" }
}

private fun switchChecks(
    site: Fixture,
    client: OkHttpClient,
) {
    println("switching")
    HttpTransport.urlSessionRequested = false
    var sessions = counted { check("with URLSession off, requests still work", client.newCall(Request.Builder().url("${site.http}/hello").build()).execute().text() == "hello") }.first
    check("and are sent by Java", sessions == 0L)
    HttpTransport.urlSessionRequested = true
    HttpTransport.nativeOverride = false
    sessions = counted { check("without the native half, requests still work", client.newCall(Request.Builder().url("${site.http}/hello").build()).execute().text() == "hello") }.first
    check("and are sent by Java", sessions == 0L)
    HttpTransport.nativeOverride = null
    val independent = OkHttpClient()
    sessions = counted { independent.newCall(Request.Builder().url("${site.http}/hello").build()).execute().close() }.first
    check("a client built from scratch (not from the host's) is sent by Java", sessions == 0L)
}

/** Starts reading a body and drops it without closing it, as careless extension code might. */
private fun abandon(
    site: Fixture,
    client: OkHttpClient,
) {
    val response = client.newCall(Request.Builder().url("${site.http}/big").build()).execute()
    check("an abandoned response has data in its temporary file",
        response.body.source().request(1) && untilStats { it[4] > 0 }[4] > 0)
    Reference.reachabilityFence(response)
}

private fun cleanupChecks() {
    println("cleanup")
    val deadline = System.currentTimeMillis() + 10_000
    var live = Natives.httpStats()[0]
    while (live != 0L && System.currentTimeMillis() < deadline) {
        System.gc()
        Thread.sleep(100)
        live = Natives.httpStats()[0]
    }
    check("every native exchange was freed, including cancelled and abandoned ones", live == 0L) { "$live alive" }
    check("no temporary response storage remains", Natives.httpStats()[4] == 0L)
}

/** The servers: plain HTTP and HTTPS (the test-only certificate) on 127.0.0.1, and a port that is not TLS. */
private class Fixture : AutoCloseable {
    class Seen(
        val path: String,
        val userAgent: String?,
        val acceptEncoding: String?,
        val cookie: String?,
        val app: String?,
        val net: String?,
        val authorization: String?,
    ) {
        override fun toString() = "$path ua=$userAgent ae=$acceptEncoding cookie=$cookie"
    }

    private val seen = Collections.synchronizedList(ArrayList<Seen>())
    private val executor = Executors.newCachedThreadPool()
    private val plain = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    private val secure = HttpsServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    private val notTls = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))

    val httpPort get() = plain.address.port
    val http get() = "http://127.0.0.1:$httpPort"
    val https get() = "https://127.0.0.1:${secure.address.port}"
    val notTlsPort get() = notTls.localPort

    init {
        val keys = KeyStore.getInstance("PKCS12")
        keys.load(javaClass.getResourceAsStream("/transport/loopback-tls.p12"), KEYSTORE_PASSWORD.toCharArray())
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, KEYSTORE_PASSWORD.toCharArray()) }
        val context = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
        secure.httpsConfigurator = HttpsConfigurator(context)
        for (server in listOf(plain, secure)) {
            server.executor = executor
            server.createContext("/") { exchange ->
                try {
                    handle(exchange, secure = server === secure)
                } catch (_: IOException) {
                    // The client went away (cancelled on purpose).
                } catch (_: InterruptedException) {
                } finally {
                    exchange.close()
                }
            }
            server.start()
        }
        thread(isDaemon = true) {
            while (!notTls.isClosed) {
                val socket = attempt { notTls.accept() }.getOrNull() ?: break
                attempt {
                    socket.use {
                        // Closing with the client's greeting unread sends a reset, which can overtake the answer.
                        it.soTimeout = 2_000
                        it.getInputStream().read(ByteArray(16 * 1024))
                        it.getOutputStream().write("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n".toByteArray())
                        it.shutdownOutput()
                        while (it.getInputStream().read() >= 0) Unit
                    }
                }
            }
        }
    }

    fun last(path: String): Seen? = synchronized(seen) { seen.lastOrNull { it.path == path } }

    fun count(path: String): Int = synchronized(seen) { seen.count { it.path == path } }

    private fun handle(
        exchange: HttpExchange,
        secure: Boolean,
    ) {
        val path = exchange.requestURI.path
        val headers = exchange.requestHeaders
        seen += Seen(
            if (secure && path == "/echo") "/echo-https" else path,
            headers.getFirst("User-Agent"),
            headers.getFirst("Accept-Encoding"),
            headers["Cookie"]?.joinToString("; "),
            headers.getFirst("X-App"),
            headers.getFirst("X-Net"),
            headers.getFirst("Authorization"),
        )
        val body = exchange.requestBody.readBytes()
        when (path) {
            "/hello" -> {
                exchange.responseHeaders.add("X-Hello", "world")
                reply(exchange, 200, "hello".toByteArray(), head = exchange.requestMethod == "HEAD")
            }
            "/multi" -> {
                exchange.responseHeaders.add("X-Multi", "one")
                exchange.responseHeaders.add("X-Multi", "two")
                reply(exchange, 200, ByteArray(0))
            }
            "/set-cookies" -> {
                exchange.responseHeaders.add("Set-Cookie", "first=1; Expires=Wed, 21 Oct 2037 07:28:00 GMT; Path=/")
                exchange.responseHeaders.add("Set-Cookie", "second=2; Path=/; HttpOnly")
                reply(exchange, 200, ByteArray(0))
            }
            "/redirect" -> {
                exchange.responseHeaders.add("Location", "/hello")
                reply(exchange, 302, ByteArray(0))
            }
            "/redirect-cookie" -> {
                exchange.responseHeaders.add("Set-Cookie", "redirect=3; Path=/")
                exchange.responseHeaders.add("Location", "/hello")
                reply(exchange, 302, ByteArray(0))
            }
            "/redirect-utf8" -> {
                // The server writes one byte per character: these two are the UTF-8 bytes of "é".
                exchange.responseHeaders.add("Location", "/echo-query?caf\u00C3\u00A9")
                reply(exchange, 302, ByteArray(0))
            }
            "/challenge" -> {
                exchange.responseHeaders.add("WWW-Authenticate", "Basic realm=fixture")
                reply(exchange, 401, "login required".toByteArray())
            }
            "/drop-after-write" -> check(body.isNotEmpty())
            "/redirect-307" -> {
                exchange.responseHeaders.add("Location", "/echo")
                reply(exchange, 307, ByteArray(0))
            }
            "/echo" -> {
                val type = headers.getFirst("Content-Type") ?: ""
                reply(exchange, 200, "${exchange.requestMethod} $type ${body.size} ${String(body)}".toByteArray())
            }
            "/echo-size" -> reply(exchange, 200, body.size.toString().toByteArray())
            "/echo-query" -> reply(exchange, 200, (exchange.requestURI.rawQuery ?: "").toByteArray())
            "/no-content" -> {
                exchange.sendResponseHeaders(204, -1)
            }
            "/gzip" -> {
                val compressed = ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(TEXT.toByteArray()) } }.toByteArray()
                exchange.responseHeaders.add("Content-Encoding", "gzip")
                reply(exchange, 200, compressed)
            }
            "/deflate" -> {
                val deflater = Deflater()
                deflater.setInput(TEXT.toByteArray())
                deflater.finish()
                val out = ByteArray(TEXT.length + 64)
                val size = deflater.deflate(out)
                exchange.responseHeaders.add("Content-Encoding", "deflate")
                reply(exchange, 200, out.copyOf(size))
            }
            "/stall-head" -> Thread.sleep(5000)
            "/stall-body" -> {
                exchange.sendResponseHeaders(200, 0)
                exchange.responseBody.write(ByteArray(1024) { 'x'.code.toByte() })
                exchange.responseBody.flush()
                Thread.sleep(5000)
            }
            "/trickle" -> {
                // 1 KiB at once (URLSession holds the head back until it can sniff the content), then a byte
                // every 100 ms.
                exchange.sendResponseHeaders(200, 0)
                exchange.responseBody.write(ByteArray(1024) { 'x'.code.toByte() })
                repeat(50) {
                    exchange.responseBody.write('x'.code)
                    exchange.responseBody.flush()
                    Thread.sleep(100)
                }
            }
            "/paced" -> {
                // The big body at about 8 MB/s, so slow readers fall behind while other requests run.
                exchange.sendResponseHeaders(200, BIG.toLong())
                var sent = 0
                while (sent < BIG) {
                    exchange.responseBody.write(bigChunk(sent / CHUNK))
                    sent += CHUNK
                    Thread.sleep(8)
                }
            }
            "/spool" -> {
                val args = exchange.requestURI.rawQuery
                val bytes = args.substringAfter("bytes=").substringBefore('&').toInt()
                val stall = args.endsWith("&stall")
                exchange.sendResponseHeaders(200, if (stall) 0 else bytes.toLong())
                val chunk = ByteArray(CHUNK)
                repeat(bytes / CHUNK) { exchange.responseBody.write(chunk) }
                if (stall) {
                    exchange.responseBody.flush()
                    Thread.sleep(5000)
                }
            }
            "/big" -> {
                exchange.sendResponseHeaders(200, BIG.toLong())
                var sent = 0
                while (sent < BIG) {
                    exchange.responseBody.write(bigChunk(sent / CHUNK))
                    sent += CHUNK
                }
            }
            else -> reply(exchange, 404, "not found".toByteArray())
        }
    }

    private fun reply(
        exchange: HttpExchange,
        status: Int,
        body: ByteArray,
        head: Boolean = false,
    ) {
        if (head) {
            exchange.responseHeaders.add("Content-Length", body.size.toString())
            exchange.sendResponseHeaders(status, -1)
            return
        }
        exchange.sendResponseHeaders(status, if (body.isEmpty()) -1 else body.size.toLong())
        if (body.isNotEmpty()) exchange.responseBody.write(body)
    }

    override fun close() {
        plain.stop(0)
        secure.stop(0)
        notTls.close()
        executor.shutdownNow()
    }

    companion object {
        val TEXT = "Shūkan transport test text. ".repeat(200)
        const val BIG = 32 * 1024 * 1024
        const val CHUNK = 64 * 1024
        private val PATTERN = ByteArray(CHUNK) { ((it * 31) xor (it ushr 8)).toByte() }

        /** Chunk n of the big body: a fixed pattern that starts with n, so chunks out of order would show. */
        fun bigChunk(n: Int): ByteArray =
            PATTERN.copyOf().also { chunk ->
                for (i in 0 until 4) chunk[i] = (n ushr (8 * i)).toByte()
            }

        val bigCrc: Long by lazy {
            val crc = CRC32()
            for (n in 0 until BIG / CHUNK) crc.update(bigChunk(n))
            crc.value
        }
    }
}
