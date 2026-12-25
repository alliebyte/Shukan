// SPDX-License-Identifier: MPL-2.0
package shukan.host.contract

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import java.io.IOException
import java.net.InetSocketAddress
import java.util.Base64
import java.util.concurrent.Executors

/**
 * The website the test extension (src/testExtension) reads. It is the JDK's own HTTP server on
 * 127.0.0.1, so the contract tests touch no outside site. The series ids `err503`, `err404`,
 * `cloudflare`, `malformed`, `slow`, `delay`, `late` and `owntimeout` make it
 * misbehave on purpose.
 */
class TestServer(
    /** Added to every answer, to look like a real site (the sweep's self-test and benchmark). */
    private val latencyMs: Long = 0,
    port: Int = 0,
    /** Told about every request before it is answered. */
    private val onRequest: ((HttpExchange) -> Unit)? = null,
) : AutoCloseable {
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", port), 0)
    private val executor = Executors.newCachedThreadPool()

    val baseUrl: String get() = "http://127.0.0.1:${server.address.port}"

    init {
        server.executor = executor
        server.createContext("/") { exchange ->
            try {
                onRequest?.invoke(exchange)
                if (latencyMs > 0) Thread.sleep(latencyMs)
                handle(exchange)
            } catch (_: InterruptedException) {
                // The server is being stopped while a deliberately slow answer was still waiting.
            } catch (e: Throwable) {
                e.printStackTrace()
                reply(exchange, 500, "text/plain", "server bug: $e")
            }
        }
        server.start()
    }

    override fun close() {
        server.stop(0)
        executor.shutdownNow()
    }

    private val series =
        mapOf(
            "alpha" to """{"title":"Alpha","author":"A. Author","artist":"A. Artist","description":"The first series.","genres":["Action","Drama"]}""",
            // No title on purpose: the host must fill it in from the series it was asked about.
            "beta" to """{"author":"B. Author","genres":[]}""",
            "gamma" to """{"title":"Gamma","description":"Only a description."}""",
            "echo" to """{"title":"Echo"}""",
        )

    private val chapters =
        mapOf(
            "alpha" to
                """[{"url":"/chapter/alpha-1","name":"Chapter 1","number":"1","scanlator":"Group A","date":1700000000000,"token":"c-alpha-1"},
                   {"url":"/chapter/alpha-2","name":"Chapter 2","number":"2.5","date":1700086400000,"token":"c-alpha-2"},
                   {"url":"/chapter/alpha-3","name":"Special","scanlator":"Group B","token":"c-alpha-3"}]""",
            "beta" to """[{"url":"/chapter/beta-1","name":"One shot","number":"1","token":"c-beta-1"}]""",
        )

    private fun handle(exchange: HttpExchange) {
        val path = exchange.requestURI.path
        val query = exchange.requestURI.rawQuery ?: ""
        val params = query.split("&").filter { it.contains("=") }.associate { it.substringBefore("=") to it.substringAfter("=") }
        val parts = path.split("/").filter { it.isNotEmpty() }

        when {
            path == "/popular" ->
                if (params["page"] == "1") {
                    list(exchange, listOf("alpha" to "Alpha", "beta" to "Beta"), next = true)
                } else {
                    list(exchange, listOf("gamma" to "Gamma"), next = false)
                }
            path == "/latest" -> list(exchange, listOf("gamma" to "Gamma", "alpha" to "Alpha"), next = false)
            // The query string is echoed back as the title, so a test can see what the extension sent.
            path == "/search" ->
                json(exchange, """{"items":[{"url":"/series/echo","title":${quote(query)},"token":"t-echo"}],"next":false}""")
            parts.size == 2 && parts[0] == "series" -> seriesDetails(exchange, parts[1], params)
            parts.size == 3 && parts[0] == "series" && parts[2] == "chapters" -> seriesChapters(exchange, parts[1], params)
            parts.size == 3 && parts[0] == "chapter" && parts[2] == "pages" -> {
                if (params["token"] != "c-${parts[1]}") {
                    reply(exchange, 400, "text/plain", "bad chapter token")
                } else {
                    json(exchange, """[{"i":0,"image":"/img/0.png"},{"i":1,"page":"/imgpage/1"},{"i":2,"image":"/img/2.png"}]""")
                }
            }
            parts.size == 2 && parts[0] == "imgpage" ->
                if (refererOk(exchange)) json(exchange, """{"image":"/img/${parts[1]}.png"}""") else reply(exchange, 403, "text/plain", "no referer")
            path == "/img/slow.png" -> {
                exchange.responseHeaders.add("Content-Type", "image/png")
                val chunk = PNG.copyOf(16 * 1024)
                exchange.sendResponseHeaders(200, 2L * chunk.size)
                try {
                    exchange.responseBody.use { body ->
                        body.write(chunk)
                        body.flush()
                        Thread.sleep(5000)
                        body.write(chunk)
                    }
                } catch (_: IOException) {
                    // The timeout test closes the connection while the response is streaming.
                }
            }
            path == "/img/dribble.png" -> {
                exchange.responseHeaders.add("Content-Type", "image/png")
                exchange.sendResponseHeaders(200, DRIBBLE.toLong())
                exchange.responseBody.use { body ->
                    repeat(4) {
                        body.write(ByteArray(DRIBBLE / 4) { 1 })
                        body.flush()
                        Thread.sleep(40)
                    }
                }
            }
            // Never stops sending (/img/endless.png), or announces a terabyte (/img/huge.png).
            path == "/img/endless.png" || path == "/img/huge.png" -> {
                exchange.responseHeaders.add("Content-Type", "image/png")
                exchange.sendResponseHeaders(200, if (path == "/img/huge.png") 1L shl 40 else 0)
                val chunk = ByteArray(64 * 1024)
                try {
                    while (true) exchange.responseBody.write(chunk)
                } catch (_: IOException) {
                    // The host gave up, as it should.
                } finally {
                    exchange.close()
                }
            }
            (parts.size == 2 && (parts[0] == "img" || parts[0] == "covers")) ->
                if (refererOk(exchange)) reply(exchange, 200, "image/png", PNG) else reply(exchange, 403, "text/plain", "no referer")
            else -> reply(exchange, 404, "text/plain", "not found")
        }
    }

    private fun seriesDetails(
        exchange: HttpExchange,
        id: String,
        params: Map<String, String>,
    ) {
        if (misbehave(exchange, id)) return
        if (params["token"] != "t-$id") return reply(exchange, 400, "text/plain", "bad series token")
        json(exchange, series[id] ?: return reply(exchange, 404, "text/plain", "no such series"))
    }

    private fun seriesChapters(
        exchange: HttpExchange,
        id: String,
        params: Map<String, String>,
    ) {
        if (misbehave(exchange, id)) return
        if (params["token"] != "t-$id") return reply(exchange, 400, "text/plain", "bad series token")
        json(exchange, chapters[id] ?: "[]")
    }

    /** Series ids that make the server misbehave. Returns true if the request was answered. */
    private fun misbehave(
        exchange: HttpExchange,
        id: String,
    ): Boolean {
        when (id) {
            "err503" -> reply(exchange, 503, "text/plain", "down for maintenance")
            "err404" -> reply(exchange, 404, "text/plain", "gone")
            "cloudflare" -> {
                exchange.responseHeaders.add("Server", "cloudflare")
                exchange.responseHeaders.add("cf-mitigated", "challenge")
                reply(exchange, 403, "text/html", "<html>Just a moment...</html>")
            }
            "malformed" -> reply(exchange, 200, "application/json", "this is not json")
            "slow" -> {
                Thread.sleep(5000)
                json(exchange, series.getValue("echo"))
            }
            "owntimeout" -> json(exchange, """{"ownTimeout":true}""")
            "late" -> {
                Thread.sleep(600)
                json(exchange, """{"late":true}""")
            }
            "delay" -> {
                Thread.sleep(600)
                json(exchange, series.getValue("echo"))
            }
            else -> return false
        }
        return true
    }

    private fun list(
        exchange: HttpExchange,
        items: List<Pair<String, String>>,
        next: Boolean,
    ) {
        val body =
            items.joinToString(",") { (id, title) ->
                """{"url":"/series/$id","title":"$title","cover":"/covers/$id.png","token":"t-$id"}"""
            }
        json(exchange, """{"items":[$body],"next":$next}""")
    }

    private fun refererOk(exchange: HttpExchange) = exchange.requestHeaders.getFirst("Referer") == "$baseUrl/"

    private fun quote(text: String) = "\"" + text.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

    private fun json(
        exchange: HttpExchange,
        body: String,
    ) = reply(exchange, 200, "application/json", body)

    private fun reply(
        exchange: HttpExchange,
        status: Int,
        contentType: String,
        body: String,
    ) = reply(exchange, status, contentType, body.toByteArray())

    private fun reply(
        exchange: HttpExchange,
        status: Int,
        contentType: String,
        body: ByteArray,
    ) {
        exchange.responseHeaders.add("Content-Type", contentType)
        exchange.sendResponseHeaders(status, body.size.toLong())
        exchange.responseBody.use { it.write(body) }
    }

    companion object {
        /** Size of /img/dribble.png, which arrives in four pieces. */
        const val DRIBBLE = 64 * 1024

        /** A valid 1x1 PNG. */
        val PNG: ByteArray =
            Base64.getDecoder().decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")
    }
}
