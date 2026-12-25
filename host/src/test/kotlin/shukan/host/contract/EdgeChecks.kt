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
import java.io.File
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
