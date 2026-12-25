// SPDX-License-Identifier: MPL-2.0
package shukan.host.contract

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import shukan.host.FileSharedPreferences
import shukan.host.MemorySharedPreferences
import shukan.host.bridge.describeFailure
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.util.zip.GZIPOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import kotlin.concurrent.thread

/*
 * Situations between two calls: one cancelled while another starts, an extension replaced while it
 * works, two extensions with the same source, an editor used twice.
 */

private fun manga(id: String) = buildJsonObject {
    put("url", "/series/$id")
    put("title", id)
    put("memo", buildJsonObject { put("token", "t-$id") })
}

private fun JsonObject.sourceId() = this["ok"]!!.jsonObject["sources"]!!.jsonArray[0].jsonObject["id"]!!.jsonPrimitive.content

private fun JsonObject.title() = this["ok"]?.jsonObject?.get("manga")?.jsonObject?.get("title")?.jsonPrimitive?.content

/** An unsigned copy of [jar] whose manifest names [packageName]; its sources have the same ids. */
private fun copyAs(
    jar: File,
    packageName: String,
    target: File,
): File {
    ZipFile(jar).use { source ->
        ZipOutputStream(target.outputStream()).use { out ->
            for (entry in source.entries()) {
                if (entry.name.startsWith("META-INF/")) continue
                out.putNextEntry(ZipEntry(entry.name))
                var bytes = source.getInputStream(entry).use { it.readBytes() }
                if (entry.name == "AndroidManifest.xml") {
                    val text = bytes.decodeToString()
                    bytes = text.replace("package=\"shukan.contracttest\"", "package=\"$packageName\"")
                        .replace("android:value=\".", "android:value=\"shukan.contracttest.").encodeToByteArray()
                }
                out.write(bytes)
                out.closeEntry()
            }
        }
    }
    return target
}

internal fun edgeChecks(
    server: TestServer,
    jar: File,
    folder: File,
    images: File,
) {
    println("Edge cases")

    fun load(file: File) = call("extension.load", buildJsonObject { put("jar", file.path) })
    val sourceId = load(jar).sourceId()

    fun details(
        id: String,
        callId: String = "edge-$id",
    ) = call("source.mangaUpdate", buildJsonObject { put("sourceId", sourceId); put("manga", manga(id)); put("fetchChapters", false) }, callId)

    // An extension's own time limit is a failure to show, not a cancellation by the app.
    val ownTimeout = details("owntimeout")
    check("an extension's own timeout is not reported as cancelled", errorCode(ownTimeout) != "cancelled") { ownTimeout.toString() }

    // The app can cancel a call that still waits for a free worker, before the host has seen it.
    call("host.cancel", buildJsonObject { put("target", "early") })
    val early = details("alpha", "early")
    check("a call cancelled before it arrived does not run", errorCode(early) == "cancelled") { early.toString() }
    val again = details("alpha", "early")
    check("only that one call is cancelled", "ok" in again) { again.toString() }

    // A page asked for again while the cancelled request for it is still ending.
    var lost = 0
    var detail = ""
    repeat(20) { round ->
        val target = File(images, "again-$round.png")
        fun page(path: String, id: String) = call("source.pageImage", buildJsonObject {
            put("sourceId", sourceId)
            put("page", buildJsonObject { put("index", 0); put("url", ""); put("imageUrl", "${server.baseUrl}/img/$path.png") })
            put("destination", target.path)
        }, id)
        val first = thread { page("slow", "again-$round") }
        val partial = File(target.path + ".tmp")
        val deadline = System.nanoTime() + 3_000_000_000L
        while (partial.length() == 0L && System.nanoTime() < deadline) Thread.sleep(1)
        val second = thread {
            val answer = page("dribble", "again-second-$round")
            if ("ok" !in answer || target.length() != TestServer.DRIBBLE.toLong()) {
                lost++
                detail = "$answer, ${target.length()} bytes"
            }
        }
        Thread.sleep(30)
        call("host.cancel", buildJsonObject { put("target", "again-$round") })
        first.join()
        second.join()
    }
    check("a page asked for again while its cancelled request ends arrives whole ($lost of 20 lost)", lost == 0) { detail }
    Thread.sleep(200)
    check("and no partial file stays", images.listFiles()!!.none { it.name.endsWith(".tmp") }) { images.list()!!.joinToString() }

    // What went wrong with the connection is not hidden by the exceptions wrapped around it.
    fun kindOf(url: String) = call("source.fetchUrl", buildJsonObject {
        put("sourceId", sourceId); put("url", url); put("destination", File(images, "kind").path)
    })["error"]?.jsonObject?.get("kind")?.jsonPrimitive?.content
    val closedPort = ServerSocket(0).use { it.localPort }
    val refused = kindOf("http://127.0.0.1:$closedPort/")
    check("a refused connection has the kind connect", refused == "connect") { "$refused" }
    // Reads the greeting before it answers: an HTTP server would wait for a line end, which only some greetings hold.
    val notTls = ServerSocket(0).use { plain ->
        val answering = kotlin.concurrent.thread(isDaemon = true) {
            runCatching {
                while (true) plain.accept().use {
                    it.getInputStream().read(ByteArray(4096))
                    it.getOutputStream().write("HTTP/1.1 400 Bad Request\r\n\r\n".toByteArray())
                }
            }
        }
        kindOf("https://127.0.0.1:${plain.localPort}/").also { plain.close(); answering.join(1000) }
    }
    check("a failed TLS handshake has the kind tls", notTls == "tls") { "$notTls" }
    val timedOut = describeFailure(IOException("timeout", SocketTimeoutException("timeout")))["kind"]?.jsonPrimitive?.content
    check("a timeout has the kind timeout", timedOut == "timeout") { "$timedOut" }

    oddAnswers(sourceId, images)

    // An update or a removal while the old version is still working.
    var late: JsonObject? = null
    val working = thread { late = details("late") }
    Thread.sleep(250)
    call("extension.unload", buildJsonObject { put("packageName", "shukan.contracttest") })
    working.join()
    check("a call finishes although its extension was unloaded meanwhile", late?.title() == "Late") { late.toString() }

    // Two extensions can carry the same source (a fork of another repository's extension).
    val twin = copyAs(jar, "shukan.contracttest.twin", File(folder, "twin.jar"))
    fun popular() = call("source.popular", buildJsonObject { put("sourceId", sourceId); put("page", 1) })
    fun unload(name: String) = call("extension.unload", buildJsonObject { put("packageName", name) })
    load(jar)
    load(twin)
    unload("shukan.contracttest")
    check("unloading one of two extensions with the same source leaves the other's", "ok" in popular()) { popular().toString() }
    load(jar)
    unload("shukan.contracttest.twin")
    check("also the other way round", "ok" in popular()) { popular().toString() }
    load(jar)
    check("and loading it again brings its source back", "ok" in popular()) { popular().toString() }

    // Android's editor starts anew after apply() and commit().
    for (preferences in listOf(MemorySharedPreferences(), FileSharedPreferences(File(folder, "editor.json")))) {
        val name = preferences.javaClass.simpleName
        val editor = preferences.edit()
        editor.clear().putString("a", "1").apply()
        preferences.edit().putString("a", "2").apply()
        editor.putString("b", "1").apply()
        check("$name: an editor used again does not repeat its earlier changes", preferences.getString("a", null) == "2") { "${preferences.all}" }
    }

    // A file that cannot be read for a moment (no file handles left, the device still locked) is not an empty one.
    val stored = File(folder, "unreadable.json")
    FileSharedPreferences(stored).edit().putString("server", "https://example.org").apply()
    stored.setReadable(false)
    val locked = FileSharedPreferences(stored)
    val saved = locked.edit().putString("quality", "high").commit()
    stored.setReadable(true)
    val early1 = FileSharedPreferences(stored).all
    check("settings that cannot be read are not overwritten", early1["server"] == "https://example.org" && !saved) { "$early1 $saved" }
    locked.edit().putString("language", "ja").apply()
    val later = FileSharedPreferences(stored).all
    check("and are complete once they can be read", later == mapOf("server" to "https://example.org", "quality" to "high", "language" to "ja")) { "$later" }

    // Signing out while the file cannot be read must not be undone when it can.
    for (clear in listOf(false, true)) {
        stored.setReadable(false)
        val signingOut = FileSharedPreferences(stored)
        signingOut.edit().run { if (clear) clear() else remove("server") }.apply()
        stored.setReadable(true)
        signingOut.edit().putString("theme", "dark").apply()
        val after = FileSharedPreferences(stored).all
        check("a ${if (clear) "clear" else "removal"} made while unreadable holds", "server" !in after && "theme" in after) { "$after" }
        FileSharedPreferences(stored).edit().putString("server", "https://example.org").apply()
    }
}

/** Answers as broken servers and proxies send them: each must fail (or not) soon, with a cause, and leave no file. */
private fun oddAnswers(
    sourceId: String,
    images: File,
) {
    val body = "x".repeat(3000).toByteArray()
    val gzip = ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(body) } }.toByteArray()

    fun answer(
        vararg headers: String,
        content: ByteArray = body,
        status: String = "HTTP/1.1 200 OK",
    ) = (listOf(status) + headers).joinToString("\r\n", postfix = "\r\n\r\n").toByteArray(Charsets.ISO_8859_1) + content

    // The answer, and the outcome: the bytes that arrive, or the error's code.
    val cases =
        listOf(
            Triple("closed without an answer", ByteArray(0), "network"),
            Triple("not HTTP", "hello\r\n".toByteArray(), "network"),
            Triple("shorter than announced", answer("Content-Length: 5000"), "network"),
            Triple("longer than announced", answer("Content-Length: 1000"), "1000"),
            Triple("no length", answer("Connection: close"), "3000"),
            Triple("a chunk cut off", answer("Transfer-Encoding: chunked", content = "bb8\r\nxxxx".toByteArray()), "network"),
            Triple("a bad chunk size", answer("Transfer-Encoding: chunked", content = "zz\r\nxxxx\r\n0\r\n\r\n".toByteArray()), "network"),
            Triple("two different lengths", answer("Content-Length: 3000", "Content-Length: 2000"), "any"),
            Triple("gzip", answer("Content-Encoding: gzip", "Content-Length: ${gzip.size}", content = gzip), "3000"),
            Triple("gzip that is not", answer("Content-Encoding: gzip", "Content-Length: 3000"), "network"),
            Triple("gzip cut off", answer("Content-Encoding: gzip", "Content-Length: 20", content = gzip.copyOf(20)), "network"),
            Triple("empty gzip", answer("Content-Encoding: gzip", "Content-Length: 0", content = ByteArray(0)), "network"),
            Triple("brotli that is not", answer("Content-Encoding: br", "Content-Length: 3000"), "any"),
            Triple("an unknown encoding", answer("Content-Encoding: rot13", "Content-Length: 3000"), "3000"),
            Triple("nothing (204)", answer(status = "HTTP/1.1 204 No Content", content = ByteArray(0)), "network"),
            Triple("not modified (304)", answer(status = "HTTP/1.1 304 Not Modified", content = ByteArray(0)), "http"),
            Triple("a status without text", answer("Content-Length: 3000", status = "HTTP/1.1 200"), "3000"),
            Triple("an unknown status", answer("Content-Length: 3000", status = "HTTP/1.1 799 Odd"), "http"),
            Triple("a redirect to itself", answer("Location: /", "Content-Length: 0", status = "HTTP/1.1 302 Found", content = ByteArray(0)), "network"),
            Triple("a redirect to nowhere", answer("Content-Length: 0", status = "HTTP/1.1 302 Found", content = ByteArray(0)), "http"),
            Triple("a redirect to a file", answer("Location: file:///etc/hosts", "Content-Length: 0", status = "HTTP/1.1 302 Found", content = ByteArray(0)), "error"),
            Triple("a header that is not ASCII", answer("X-Odd: \u00e9\u00ff", "Content-Length: 3000"), "3000"),
            Triple("a content type that is none", answer("Content-Type: ;;charset=nope", "Content-Length: 3000"), "3000"),
        )
    for ((name, bytes, expected) in cases) {
        ServerSocket(0, 50, InetAddress.getByName("127.0.0.1")).use { socket ->
            thread(isDaemon = true) {
                while (true) {
                    val connection = try { socket.accept() } catch (_: IOException) { break }
                    thread(isDaemon = true) {
                        try {
                            connection.use {
                                it.soTimeout = 3_000
                                val input = it.getInputStream()
                                var end = 0
                                while (end < 4) { // up to the empty line
                                    val c = input.read()
                                    if (c < 0) return@use
                                    end = if (c == (if (end % 2 == 0) 13 else 10)) end + 1 else 0
                                }
                                it.getOutputStream().write(bytes)
                                it.shutdownOutput()
                                while (input.read() >= 0) Unit
                            }
                        } catch (_: IOException) {
                        }
                    }
                }
            }
            val target = File(images, "odd.png")
            target.delete()
            val started = System.nanoTime()
            val result = call("source.fetchUrl", buildJsonObject {
                put("sourceId", sourceId); put("url", "http://127.0.0.1:${socket.localPort}/"); put("destination", target.path)
            })
            val millis = (System.nanoTime() - started) / 1_000_000
            val outcome = errorCode(result) ?: "${target.length()}"
            val clean = !File(target.path + ".tmp").exists() && (errorCode(result) == null) == target.exists()
            check("odd answer: $name", (outcome == expected || expected == "any" || (expected == "error" && errorCode(result) != null)) && millis < 5_000 && clean) { "$outcome after $millis ms, clean: $clean: $result" }
        }
    }
}
