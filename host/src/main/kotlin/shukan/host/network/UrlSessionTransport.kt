// SPDX-License-Identifier: MPL-2.0
package shukan.host.network

import eu.kanade.tachiyomi.network.ImageProgressInterceptor

import okhttp3.Call
import okhttp3.Headers
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.Source
import okio.Timeout
import okio.buffer
import shukan.host.bridge.CallState
import shukan.host.natives.Natives
import shukan.host.web.Clearances
import java.io.IOException
import java.io.InterruptedIOException
import java.lang.ref.Cleaner
import java.net.ConnectException
import java.net.ProtocolException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException

/**
 * Which transport the host's OkHttp client uses for its HTTP exchanges.
 *
 * Experimental and off by default everywhere, the app included: `-Dshukan.httpTransport=urlsession`
 * (a Debug build of the app passes it with the launch argument `--http-transport urlsession`) sends them
 * through URLSession (`app/Shukan/Natives/ShukanHTTP.m`) whenever the native half is linked in; anything
 * else keeps Java's own sockets and TLS. See [UrlSessionRouting] for where the switch sits in OkHttp's
 * chain.
 */
object HttpTransport {
    const val PROPERTY = "shukan.httpTransport"
    const val URLSESSION = "urlsession"

    /** Whether URLSession was asked for (the property, or a test). */
    @Volatile
    @JvmStatic
    var urlSessionRequested: Boolean = System.getProperty(PROPERTY) == URLSESSION

    /** Tests set this to pretend the native half is missing (null: ask the natives). */
    @Volatile
    internal var nativeOverride: Boolean? = null

    private val nativeLinked: Boolean by lazy {
        try {
            Natives.httpAvailable()
        } catch (_: LinkageError) {
            false
        }
    }

    @JvmStatic
    fun urlSessionEnabled(): Boolean = urlSessionRequested && (nativeOverride ?: nativeLinked)

    /**
     * Whether exchanges with [url]'s host go through URLSession: when it was asked for, or, whatever the
     * setting, while the host has a Cloudflare clearance from one of the app's web views
     * ([shukan.host.web.Clearances]), which Cloudflare honours only from the same network stack.
     */
    @JvmStatic
    fun urlSessionFor(url: HttpUrl): Boolean =
        (nativeOverride ?: nativeLinked) && (urlSessionRequested || shukan.host.web.Clearances.has(url))

    /** Exchanges sent through URLSession / handed to Java's TLS after URLSession refused; for tests. */
    internal val urlSessionExchanges = AtomicLong()
    internal val javaFallbacks = AtomicLong()

    /** Enabled only by the test image probe, which needs the final exchange rather than a hop count. */
    @Volatile
    internal var imageRouteObserver: ((String, String) -> Unit)? = null

    internal object NativeRoute

    internal fun observeImageRoute(fileName: String, response: Response) {
        val observer = imageRouteObserver ?: return
        val network = response.networkResponse
        val route = when {
            network == null -> "unknown"
            network.request.tag(NativeRoute::class.java) != null -> "urlsession"
            else -> "java"
        }
        observer(fileName, route)
    }
}

/** Whether the chain an exchange is about to be sent with still has the host client's connection settings. */
fun interface ConnectionSettingsCheck {
    fun matches(chain: Interceptor.Chain): Boolean
}

/**
 * The last stage before the network in the chain [UrlSessionRouting] builds, one per call: it sends the
 * request through URLSession without applying native redirects or cookies. OkHttp's application
 * interceptors and follow-up machinery still run with the documented transport differences.
 * Calling `chain.proceed` instead hands the exchange to OkHttp's own
 * connection (ConnectInterceptor, CallServerInterceptor) with the chain's settings, which is how
 * requests URLSession must not or cannot carry go out, and how a host whose TLS URLSession refuses is
 * reached.
 *
 * [deadlineNanos] is captured when routing starts and enforced until the body is read or closed.
 * OkHttp ends its timeout at the response head when there is no Java connection. Zero means no deadline.
 */
internal class UrlSessionStage(
    private val settings: ConnectionSettingsCheck,
    private val deadlineNanos: Long,
    private val progress: ImageProgressInterceptor?,
) : Interceptor {
    @Volatile
    private var callerEncoding = false

    /**
     * Runs after every application interceptor and before BridgeInterceptor: an `Accept-Encoding` set by
     * the caller (or any application interceptor) means OkHttp hands the encoded bytes back, which
     * URLSession (it always decodes) cannot represent, so such a call stays on Java.
     */
    val encodingProbe =
        Interceptor { chain ->
            if (chain.request().header("Accept-Encoding") != null) callerEncoding = true
            chain.proceed(chain.request())
        }

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val origin = originOf(request.url)
        // A clearance is honoured only with the User-Agent it was issued to, whatever an extension's
        // interceptors set after the Cloudflare one (even a second User-Agent line). Java keeps the
        // request as it was.
        val clearanceAgent = Clearances.userAgentFor(request.url)
        val sent = if (clearanceAgent == null) request else request.newBuilder().header("User-Agent", clearanceAgent).build()
        if (!HttpTransport.urlSessionFor(request.url) ||
            // An application interceptor may have changed pins, trust, verifier, DNS, proxy or sockets
            // with chain.withX(...); only Java's connection honours those.
            !settings.matches(chain) ||
            callerEncoding ||
            // No Accept-Encoding from BridgeInterceptor (a Range request): URLSession would add its own.
            request.header("Accept-Encoding") == null ||
            JavaOnlyOrigins.contains(origin) ||
            !urlSessionCanCarry(sent)
        ) {
            return chain.proceed(request)
        }
        val call = chain.call()
        val callState = CallState.current.get()
        if (isCancelled(call, callState)) throw IOException("Canceled")
        if (deadlineNanos != 0L && System.nanoTime() - deadlineNanos >= 0) throw InterruptedIOException("timeout")

        val headers = ArrayList<String>(sent.headers.size * 2)
        for ((name, value) in sent.headers) {
            if (!name.equals("Host", ignoreCase = true) && !name.equals("Connection", ignoreCase = true)) {
                headers += name
                headers += value
            }
        }
        val sentAt = System.currentTimeMillis()
        val raw =
            Natives.httpStart(request.url.toString(), request.method, headers.toTypedArray(), chain.readTimeoutMillis())
        if (raw == 0L) return chain.proceed(request)
        HttpTransport.urlSessionExchanges.incrementAndGet()
        val handle = NativeHandle(raw, call, callState, deadlineNanos)
        try {
            while (true) {
                handle.stopIfDue()
                val state = handle.await()
                handle.stopIfDue()
                when (state) {
                    Natives.HTTP_PENDING -> continue
                    Natives.HTTP_RESPONSE -> {
                        val response = response(request, handle, sentAt)
                        return progress?.wrap(response) ?: response
                    }
                    else -> {
                        val failure = handle.failure()
                        handle.close()
                        if (failure.isTlsRefusal()) {
                            JavaOnlyOrigins.add(origin)
                        }
                        if (mayRetryWithJava(failure, request.method)) {
                            HttpTransport.javaFallbacks.incrementAndGet()
                            return chain.proceed(request)
                        }
                        throw failure.toException()
                    }
                }
            }
        } catch (failure: Throwable) {
            handle.close()
            throw failure
        }
    }

    private fun response(
        request: Request,
        handle: NativeHandle,
        sentAt: Long,
    ): Response {
        val status = handle.status()
        val headers = responseHeaders(handle.headers())
        val contentType = headers["Content-Type"]?.toMediaTypeOrNull()
        val body: ResponseBody =
            if (!promisesBody(request.method, status)) {
                handle.close()
                ByteArray(0).toResponseBody(contentType)
            } else {
                val source = NativeBodySource(handle)
                CLEANER.register(source, handle)
                OpenBodies.watch(handle)
                source.buffer().asResponseBody(contentType, headers["Content-Length"]?.toLongOrNull() ?: -1L)
            }
        return Response
            .Builder()
            .request(
                if (HttpTransport.imageRouteObserver != null) {
                    request.newBuilder().tag(HttpTransport.NativeRoute::class.java, HttpTransport.NativeRoute).build()
                } else {
                    request
                },
            )
            .protocol(Protocol.HTTP_1_1)
            .code(status)
            .message(reasonPhrase(status))
            .headers(headers)
            .body(body)
            .sentRequestAtMillis(sentAt)
            .receivedResponseAtMillis(System.currentTimeMillis())
            .build()
    }

    companion object {
        /** How long a native wait lasts before the thread looks at cancellation again. */
        const val POLL_MILLIS = 50

        /** Only bodyless, safe requests are eligible for an exchange. */
        val SAFE_METHODS = setOf("GET", "HEAD", "OPTIONS")

        private val CLEANER: Cleaner get() = Natives.Leftovers.CLEANER

        /** Headers URLSession documents as reserved: it may drop or replace them, so Java sends these. */
        private val RESERVED = setOf("authorization", "proxy-authorization", "proxy-authenticate", "www-authenticate")

        private val UNSUPPORTED =
            setOf("upgrade", "expect", "proxy-connection", "content-length", "transfer-encoding", "te", "keep-alive")

        /**
         * Whether URLSession sends this request as OkHttp built it. Upgrades (WebSocket), `Expect`
         * handshakes, the headers URLSession reserves for itself, repeated fields and a Host header that
         * differs from the URL's would all be changed or refused by URLSession, so Java sends those.
         */
        @JvmStatic
        fun urlSessionCanCarry(request: Request): Boolean {
            if (request.body != null || request.method !in SAFE_METHODS) return false
            val url = request.url
            if (url.scheme != "http" && url.scheme != "https") return false
            // A repeated request field (two Cookie lines, say) would be joined with commas by URLSession,
            // which is not the same thing for every field.
            if (request.headers.names().size != request.headers.size) return false
            for (name in request.headers.names()) {
                val lower = name.lowercase()
                if (lower in RESERVED || lower in UNSUPPORTED) return false
            }
            val connection = request.header("Connection")
            if (connection != null && !connection.equals("Keep-Alive", ignoreCase = true)) return false
            val host = request.header("Host")
            return host == null || host == hostHeader(url)
        }

        private fun hostHeader(url: HttpUrl): String {
            val host = if (url.host.contains(':')) "[${url.host}]" else url.host
            return if (url.port != HttpUrl.defaultPort(url.scheme)) "$host:${url.port}" else host
        }

        fun originOf(url: HttpUrl): String = "${url.scheme}://${hostHeader(url)}"

        private fun isCancelled(
            call: Call,
            callState: CallState?,
        ) = call.isCanceled() || callState?.cancelled == true

        /** OkHttp's rule (HttpHeaders.promisesBody) for a response head that comes without a body. */
        private fun promisesBody(
            method: String,
            status: Int,
        ): Boolean = method != "HEAD" && status !in 100..199 && status != 204 && status != 304

        /**
         * The response headers. URLSession joins repeated fields with ", ", which is equivalent for
         * list-valued fields but not for Set-Cookie (an Expires date has a comma), so Set-Cookie is split
         * back where a comma is followed by the next cookie's `name=`. URLSession also decodes gzip,
         * deflate and Brotli bodies itself; then the encoding and its length no longer describe the bytes,
         * so both are removed, as OkHttp's own BridgeInterceptor does after decoding.
         */
        @JvmStatic
        fun responseHeaders(pairs: Array<String>): Headers {
            val builder = Headers.Builder()
            var index = 0
            while (index + 1 < pairs.size) {
                val name = pairs[index]
                val value = asUtf8(pairs[index + 1])
                index += 2
                val values = if (name.equals("Set-Cookie", ignoreCase = true)) splitSetCookie(value) else listOf(value)
                for (one in values) {
                    try {
                        builder.addUnsafeNonAscii(name, one)
                    } catch (_: IllegalArgumentException) {
                        // A name OkHttp cannot represent; OkHttp's own reader would have rejected the response.
                    }
                }
            }
            val encoding = builder["Content-Encoding"]
            if (encoding != null && decodedByUrlSession(encoding)) {
                builder.removeAll("Content-Encoding")
                builder.removeAll("Content-Length")
            }
            return builder.build()
        }

        /** URLSession reads header bytes as Latin-1, OkHttp as UTF-8 (a Location with Japanese in it). */
        private fun asUtf8(value: String): String =
            if (value.all { it.code < 0x80 } || value.any { it.code > 0xFF }) {
                value
            } else {
                String(value.toByteArray(Charsets.ISO_8859_1), Charsets.UTF_8)
            }

        private val DECODED_ENCODINGS = setOf("gzip", "x-gzip", "deflate", "br")

        private fun decodedByUrlSession(encoding: String): Boolean =
            encoding.split(',').map { it.trim().lowercase() }.filter { it.isNotEmpty() }.let { codings ->
                codings.isNotEmpty() && codings.all { it in DECODED_ENCODINGS }
            }

        private val NEXT_COOKIE = Regex(""",(?=\s*[^\s;,=]+=)""")

        @JvmStatic
        fun splitSetCookie(joined: String): List<String> {
            var quoted = false
            var scanned = 0
            var start = 0
            return buildList {
                for (separator in NEXT_COOKIE.findAll(joined)) {
                    val end = separator.range.first
                    while (scanned < end) {
                        if (joined[scanned++] == '"') quoted = !quoted
                    }
                    if (!quoted) {
                        add(joined.substring(start, end).trim())
                        start = end + 1
                    }
                }
                add(joined.substring(start).trim())
            }.filter { it.isNotEmpty() }
        }

        /**
         * Whether a failed URLSession exchange may be sent again over Java's TLS: only for a safe method
         * (GET, HEAD, OPTIONS), and only when URLSession refused the connection itself (App Transport
         * Security, or its TLS handshake or certificate evaluation) before any response arrived and
         * before any body byte left. Java then applies its own default trust to the host, exactly as it
         * did before URLSession existed; nothing is trusted that Java would not trust.
         */
        @JvmStatic
        fun mayRetryWithJava(
            failure: NativeFailure,
            method: String,
        ): Boolean = method in SAFE_METHODS && failure.isTlsRefusal()

        // NSURLError codes (Foundation's NSURLError.h).
        const val ERROR_SPOOL_LIMIT = 1L // in HTTP_DOMAIN_SHUKAN: see ShukanHTTP.m
        const val ERROR_SPOOL_IO = 2L
        const val ERROR_CANCELLED = -999L
        const val ERROR_TIMED_OUT = -1001L
        const val ERROR_ATS = -1022L
        const val ERROR_SECURE_CONNECTION_FAILED = -1200L
        const val ERROR_CERTIFICATE_NOT_YET_VALID = -1204L

        private val REASONS =
            mapOf(
                200 to "OK", 201 to "Created", 202 to "Accepted", 204 to "No Content", 206 to "Partial Content",
                301 to "Moved Permanently", 302 to "Found", 303 to "See Other", 304 to "Not Modified",
                307 to "Temporary Redirect", 308 to "Permanent Redirect", 400 to "Bad Request",
                401 to "Unauthorized", 403 to "Forbidden", 404 to "Not Found", 405 to "Method Not Allowed",
                408 to "Request Timeout", 409 to "Conflict", 410 to "Gone", 429 to "Too Many Requests",
                500 to "Internal Server Error", 502 to "Bad Gateway", 503 to "Service Unavailable",
                504 to "Gateway Timeout",
            )

        /** URLSession does not report the server's reason phrase; this is the standard one, or "". */
        fun reasonPhrase(status: Int): String = REASONS[status] ?: ""
    }
}

/** A failed URLSession exchange as the native half reports it. */
class NativeFailure(
    val code: Long,
    val domain: Int,
    val bytesSent: Long,
    val hadResponse: Boolean,
) {
    /** URLSession refused the connection itself before any response arrived and any body byte left. */
    fun isTlsRefusal(): Boolean =
        domain == Natives.HTTP_DOMAIN_URL && !hadResponse && bytesSent == 0L &&
            (code == UrlSessionStage.ERROR_ATS ||
                code in UrlSessionStage.ERROR_CERTIFICATE_NOT_YET_VALID..UrlSessionStage.ERROR_SECURE_CONNECTION_FAILED)

    /**
     * The Java exception the bridge's error rules expect (`network` kinds: dns, connect, timeout, tls,
     * other). The message names only the error code: never the URL, a header or a body.
     */
    fun toException(): IOException {
        if (domain == Natives.HTTP_DOMAIN_SHUKAN) {
            return IOException(
                if (code == UrlSessionStage.ERROR_SPOOL_LIMIT) "URLSession response exceeded temporary storage limit"
                else "URLSession response temporary storage failed ($code)",
            )
        }
        val label = "URLSession error $code"
        if (domain == Natives.HTTP_DOMAIN_URL) {
            return when (code) {
                UrlSessionStage.ERROR_CANCELLED -> IOException("Canceled")
                UrlSessionStage.ERROR_TIMED_OUT -> SocketTimeoutException("timeout ($label)")
                -1003L, -1006L -> UnknownHostException("host not found ($label)")
                -1004L, -1009L, -1018L, -1020L -> ConnectException("could not connect ($label)")
                -1005L -> SocketException("connection lost ($label)")
                -1200L, -1205L, -1206L -> SSLHandshakeException("TLS handshake failed ($label)")
                in -1204L..-1201L -> SSLPeerUnverifiedException("certificate not trusted ($label)")
                -1011L, -1017L -> ProtocolException("bad server response ($label)")
                else -> IOException(label)
            }
        }
        if (domain == Natives.HTTP_DOMAIN_POSIX) {
            return when (code) {
                60L -> SocketTimeoutException("timeout (POSIX $code)") // ETIMEDOUT
                61L, 65L -> ConnectException("could not connect (POSIX $code)") // ECONNREFUSED, EHOSTUNREACH
                else -> SocketException("socket error (POSIX $code)")
            }
        }
        return IOException(label)
    }
}

/**
 * One native exchange. Every native call goes through here under this object's lock, so a body being
 * read on one thread and closed or stopped on another never touch a freed handle; [close] frees it once.
 * It is also the [Cleaner] action of a response body nobody closed, and what [OpenBodies] stops when the
 * OkHttp call or the bridge call is cancelled or the call's deadline passes, read or not.
 */
internal class NativeHandle(
    private val raw: Long,
    private val call: Call,
    private val callState: CallState?,
    private val deadlineNanos: Long,
) : Runnable {
    private var closed = false
    private var stopped: IOException? = null

    /** Why the exchange must stop now (cancelled, or past the call's deadline), or null. */
    fun dueReason(): IOException? =
        when {
            call.isCanceled() || callState?.cancelled == true -> IOException("Canceled")
            deadlineNanos != 0L && System.nanoTime() - deadlineNanos >= 0 -> InterruptedIOException("timeout")
            else -> null
        }

    /** Closes the exchange and throws if it is due to stop. */
    fun stopIfDue() {
        dueReason()?.let {
            stop(it)
            throw it
        }
    }

    /** Stops the exchange (the native transfer is cancelled and freed); a later read throws [reason]. */
    @Synchronized
    fun stop(reason: IOException) {
        if (!closed) stopped = reason
        close()
    }

    private fun waitMillis(): Int {
        if (deadlineNanos == 0L) return UrlSessionStage.POLL_MILLIS
        val left = (deadlineNanos - System.nanoTime()) / 1_000_000
        return left.coerceIn(1, UrlSessionStage.POLL_MILLIS.toLong()).toInt()
    }

    @Synchronized
    fun await(): Int {
        check(!closed) { "closed" }
        return Natives.httpAwait(raw, waitMillis())
    }

    @Synchronized
    fun status(): Int {
        check(!closed) { "closed" }
        return Natives.httpStatus(raw)
    }

    @Synchronized
    fun headers(): Array<String> {
        check(!closed) { "closed" }
        return Natives.httpHeaders(raw)
    }

    @Synchronized
    fun failure(): NativeFailure {
        if (closed) throw stopped ?: IOException("closed")
        val values = Natives.httpFailure(raw)
        return NativeFailure(values[0], values[1].toInt(), values[2], values[3] != 0L)
    }

    @Synchronized
    fun read(
        buffer: ByteArray,
        length: Int,
    ): Int {
        if (closed) throw stopped ?: IOException("closed")
        return Natives.httpRead(raw, buffer, 0, length, waitMillis())
    }

    @Synchronized
    fun close() {
        if (!closed) {
            closed = true
            Natives.httpClose(raw)
            OpenBodies.forget(this)
        }
    }

    override fun run() = close()
}

/**
 * Response bodies handed to OkHttp and not yet finished. A body that is held but not read would
 * otherwise keep its transfer running after its call is cancelled or times out; a watcher thread looks
 * at them every [UrlSessionStage.POLL_MILLIS] while there are any, and stops those that are due.
 */
internal object OpenBodies {
    private val open = ConcurrentHashMap.newKeySet<NativeHandle>()
    private val lock = Object()
    private var watcher: Thread? = null

    fun watch(handle: NativeHandle) {
        open += handle
        synchronized(lock) {
            if (watcher == null) {
                watcher =
                    Thread(::run, "shukan-http-watch").apply {
                        isDaemon = true
                        start()
                    }
            }
            lock.notifyAll()
        }
    }

    fun forget(handle: NativeHandle) {
        open -= handle
    }

    private fun run() {
        while (true) {
            synchronized(lock) {
                while (open.isEmpty()) lock.wait()
            }
            Thread.sleep(UrlSessionStage.POLL_MILLIS.toLong())
            for (handle in open) handle.dueReason()?.let(handle::stop)
        }
    }
}

/**
 * A response body read from URLSession as Java asks for it. Cancelling the OkHttp call or the bridge
 * call, or passing the call's deadline, stops the transfer (here at the next read, or by [OpenBodies]
 * when nobody reads).
 */
private class NativeBodySource(
    private val handle: NativeHandle,
) : Source {
    private var chunk = ByteArray(0)
    private var exhausted = false

    override fun read(
        sink: Buffer,
        byteCount: Long,
    ): Long {
        require(byteCount >= 0) { "byteCount < 0: $byteCount" }
        if (byteCount == 0L) return 0L
        if (exhausted) return -1L
        val wanted = minOf(byteCount, MAX_CHUNK.toLong()).toInt()
        if (chunk.size < wanted) chunk = ByteArray(wanted)
        while (true) {
            handle.stopIfDue()
            val count = handle.read(chunk, wanted)
            handle.stopIfDue()
            when {
                count > 0 -> {
                    sink.write(chunk, 0, count)
                    return count.toLong()
                }
                count == Natives.HTTP_READ_END -> {
                    exhausted = true
                    handle.close()
                    return -1L
                }
                count == Natives.HTTP_READ_FAILED -> {
                    val failure = handle.failure()
                    handle.close()
                    throw failure.toException()
                }
            }
        }
    }

    override fun timeout(): Timeout = Timeout.NONE

    override fun close() = handle.close()

    private companion object {
        const val MAX_CHUNK = 64 * 1024
    }
}

/**
 * Origins (scheme, host, port) URLSession declined with an eligible early TLS or ATS error. They go
 * directly through Java for later requests. Bounded: cleared when full.
 */
internal object JavaOnlyOrigins {
    private const val LIMIT = 256
    private val origins = ConcurrentHashMap.newKeySet<String>()

    fun contains(origin: String) = origin in origins

    fun add(origin: String) {
        if (origins.size >= LIMIT) origins.clear()
        origins += origin
    }

    fun clear() = origins.clear()
}
