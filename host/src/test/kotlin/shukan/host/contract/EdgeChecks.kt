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
import java.io.File
import java.io.IOException
import java.net.ServerSocket
import java.net.SocketTimeoutException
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
    val notTls = kindOf(server.baseUrl.replace("http:", "https:"))
    check("a failed TLS handshake has the kind tls", notTls == "tls") { "$notTls" }
    val timedOut = describeFailure(IOException("timeout", SocketTimeoutException("timeout")))["kind"]?.jsonPrimitive?.content
    check("a timeout has the kind timeout", timedOut == "timeout") { "$timedOut" }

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
}
