// SPDX-License-Identifier: MPL-2.0
package shukan.host.real

import android.graphics.BitmapFactory
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import shukan.host.Bridge
import shukan.host.SweepPacingInterceptor
import java.io.File
import java.nio.file.Files
import kotlin.system.exitProcess

/*
 * Walks real extensions through the bridge, one request at a time, and prints one tab-separated
 * line per step. It contacts real sites, so it is never part of the contract tests:
 *
 *     RealRunnerKt <outputFile.tsv> <delayMs> [--read-pages] <extension.jar>...
 *
 * In the iOS Simulator the app calls runFromFile instead (tools/sweep.sh with SWEEP_IN=simulator),
 * so the same walk runs on the iOS build of the VM.
 *
 * Per source: filters, popular, search ("a" plus a filter if one is simple), series details and
 * chapters of the first popular title, the first chapter's pages, and the first page's image.
 * Columns: jar, source id, source name, step, ok/FAIL, milliseconds, detail.
 * A step that fails stops that source, not the others. `delayMs` is the pause between requests.
 * Next to the output it keeps `<outputFile>.done`, the jars whose walk finished.
 * With --read-pages, fetches and decodes the first three pages (or the whole chapter if shorter).
 *
 * SweepWorker.kt runs the same walk in a long-lived process for tools/sweep-parallel.py.
 */

private var counter = 0

/** Watchdog beyond the bridge's default deadline, in case the bridge cannot answer at all. */
private const val CALL_LIMIT_MS = 125_000L
private const val CANCEL_GRACE_MS = 15_000L

/** Set when a call could not be stopped; the rest of that extension is skipped. */
private var abandoned = false

private fun call(method: String, args: JsonObject): JsonObject {
    val id = "r-${++counter}"
    val request = buildJsonObject {
        put("id", id)
        put("method", method)
        put("args", args)
    }.toString()
    var answer: String? = null
    val worker = Thread { answer = Bridge.call(request) }.apply { isDaemon = true; start() }
    worker.join(CALL_LIMIT_MS)
    if (worker.isAlive) {
        Bridge.call(buildJsonObject {
            put("id", "${id}-cancel")
            put("method", "host.cancel")
            put("args", buildJsonObject { put("target", id) })
        }.toString())
        worker.join(CANCEL_GRACE_MS)
        if (worker.isAlive) {
            return hung(id)
        }
    }
    return Json.parseToJsonElement(answer!!).jsonObject
}

/** The answer for a call that could not be stopped; the rest of the extension is skipped. */
private fun hung(id: String): JsonObject {
    abandoned = true
    return Json.parseToJsonElement("""{"id":"$id","error":{"code":"hung","message":"no answer after ${CALL_LIMIT_MS / 1000} s and the cancel did not stop it"}}""").jsonObject
}

private fun String.clean() = replace('\t', ' ').replace('\n', ' ').take(900)

fun main(args: Array<String>) {
    run(args.toList())
    exitProcess(0)
}

/**
 * The entry point for the app's sweep mode: [argumentsFile] holds the arguments of [main], one per
 * line. Returns the summary line instead of ending the process.
 */
fun runFromFile(argumentsFile: String): String =
    run(File(argumentsFile).readLines().filter { it.isNotBlank() })

private fun run(args: List<String>): String {
    counter = 0
    val output = File(args[0])
    val delay = args[1].toLong()
    val readPages = args.getOrNull(2) == "--read-pages"
    val jars = args.drop(if (readPages) 3 else 2)
    output.parentFile?.mkdirs()
    output.writeText("")
    // The jars whose walk finished, one per line, so a later run (SWEEP_SKIP) can tell a complete
    // extension from one that was stopped half way.
    val done = File(output.path + ".done").apply { writeText("") }
    val walker = Walker(delay, readPages) { line ->
        println(line)
        output.appendText(line + "\n")
    }
    walker.initHost()
    for (jar in jars) {
        // A walk cut short by a call that could not be stopped is not finished: SWEEP_SKIP walks it again.
        if (walker.walk(jar)) done.appendText(File(jar).name + "\n")
    }

    val summary = "done: ${walker.failed} failed step(s); results in ${output.path}"
    println(summary)
    return summary
}

/** Which steps a source gets: everything (the default), or only the way to its first image. */
internal enum class StepSet { FULL, FIRST_IMAGE }

/**
 * Walks extensions one at a time and hands each result line to [emit]. Options come from system
 * properties so the command line and the app's sweep mode stay as they were:
 * `shukan.sweep.steps` (`full` or `first-image`: popular, series details and chapters, pages, image)
 * and `shukan.sweep.maxSources` (walk at most this many sources of each extension).
 * With per-host pacing on (SweepPacingInterceptor) there is no pause between steps: the pacing waits
 * only before requests to a busy host, and steps that do not touch the network do not wait.
 */
internal class Walker(
    private val delay: Long,
    private val readPages: Boolean = false,
    private val emit: (String) -> Unit,
) {
    var failed = 0
        private set
    private val steps = when (System.getProperty("shukan.sweep.steps") ?: "full") {
        "full" -> StepSet.FULL
        "first-image" -> StepSet.FIRST_IMAGE
        else -> error("shukan.sweep.steps must be full or first-image")
    }
    private val maxSources = System.getProperty("shukan.sweep.maxSources")?.toInt() ?: Int.MAX_VALUE
    // Test hook for the sweep's self-test: the first step of this jar behaves as a call that could not be stopped.
    private val hangJar = System.getProperty("shukan.sweep.testHangJar")
    private val pause = if (SweepPacingInterceptor.isEnabled()) 0L else delay
    private val data = Files.createTempDirectory("shukan-real-data").toFile()
    private val images = Files.createTempDirectory("shukan-real-images").toFile()

    fun initHost() {
        val init = call("host.init", buildJsonObject {
            put("dataDirectory", data.path)
            put("contractVersion", 1)
        })
        check(init.containsKey("ok")) { "host.init failed: $init" }
    }

    private fun note(jar: String, source: JsonObject?, step: String, response: JsonObject?, detail: String, ms: Long) {
        val ok = response == null || response.containsKey("ok")
        if (!ok) failed++
        val line = listOf(
            File(jar).name,
            source?.get("id")?.jsonPrimitive?.content ?: "",
            source?.get("name")?.jsonPrimitive?.content ?: "",
            step,
            if (ok) "ok" else "FAIL",
            ms.toString(),
            detail.clean(),
        ).joinToString("\t")
        emit(line)
    }

    private fun errorText(response: JsonObject): String {
        val error = response["error"]?.jsonObject ?: return "no ok and no error"
        val code = error["code"]?.jsonPrimitive?.content
        val status = error["status"]?.jsonPrimitive?.contentOrNull
        val stack = error["stack"]?.jsonArray?.take(12)?.joinToString(" ¦ ") { it.jsonPrimitive.content.trim() }
        return "$code ${status ?: ""} ${error["message"]?.jsonPrimitive?.contentOrNull ?: ""}" + (stack?.let { " ¦¦ $it" } ?: "")
    }

    /**
     * Walks one extension. Returns false if a call could not be stopped: the rest of the extension was
     * skipped, so the walk is not finished, and the process should not be reused.
     */
    fun walk(jar: String): Boolean {
        abandoned = false
        val loaded = call("extension.load", buildJsonObject { put("jar", File(jar).canonicalPath) })
        if (!loaded.containsKey("ok")) {
            note(jar, null, "extension.load", loaded, errorText(loaded), loaded["elapsedMs"]?.jsonPrimitive?.int?.toLong() ?: 0)
            return !abandoned
        }
        val sources = loaded["ok"]!!.jsonObject["sources"]!!.jsonArray.map { it.jsonObject }
        note(jar, null, "extension.load", loaded, "${sources.size} sources", loaded["elapsedMs"]!!.jsonPrimitive.int.toLong())

        for (source in sources.take(maxSources)) {
            if (abandoned) break
            val id = source["id"]!!.jsonPrimitive.content
            fun step(name: String, method: String, extra: JsonObject.() -> Map<String, JsonElement>, describe: (JsonObject) -> String): JsonObject? {
                if (abandoned) return null
                if (pause > 0) Thread.sleep(pause)
                val arguments = buildJsonObject {
                    put("sourceId", id)
                    extra(JsonObject(emptyMap())).forEach { (k, v) -> put(k, v) }
                }
                val response = if (hangJar == File(jar).name) hung("r-${++counter}") else call(method, arguments)
                val ms = response["elapsedMs"]?.jsonPrimitive?.int?.toLong() ?: 0
                if (response.containsKey("ok")) {
                    note(jar, source, name, response, describe(response["ok"]!!.jsonObject), ms)
                    return response["ok"]!!.jsonObject
                }
                note(jar, source, name, response, errorText(response), ms)
                return null
            }

            if (steps == StepSet.FULL) {
                step("filters", "source.filters", { emptyMap() }) { ok ->
                    ok["filters"]!!.jsonArray.joinToString(",") { it.jsonObject["type"]!!.jsonPrimitive.content }
                }
            }
            val popular = step("popular", "source.popular", { mapOf("page" to JsonPrimitive(1)) }) { ok ->
                "${ok["mangas"]!!.jsonArray.size} titles, next=${ok["hasNextPage"]}"
            } ?: continue
            if (steps == StepSet.FULL) {
                if (source["supportsLatest"]?.jsonPrimitive?.content == "true") {
                    step("latest", "source.latest", { mapOf("page" to JsonPrimitive(1)) }) { ok -> "${ok["mangas"]!!.jsonArray.size} titles" }
                }
                step("search", "source.search", { mapOf("page" to JsonPrimitive(1), "query" to JsonPrimitive("a")) }) { ok ->
                    "${ok["mangas"]!!.jsonArray.size} titles"
                }
            }
            val manga = popular["mangas"]!!.jsonArray.firstOrNull() ?: continue
            val update = step("mangaUpdate", "source.mangaUpdate", { mapOf("manga" to manga) }) { ok ->
                val m = ok["manga"]!!.jsonObject
                "${m["title"]?.jsonPrimitive?.contentOrNull}; ${ok["chapters"]!!.jsonArray.size} chapters; status ${m["status"]?.jsonPrimitive?.contentOrNull}"
            } ?: continue
            // The newest chapter is first in the list; a chapter that really has pages is the usual case.
            val chapter = update["chapters"]!!.jsonArray.firstOrNull() ?: continue
            val pages = step("pages", "source.pages", { mapOf("chapter" to chapter) }) { ok ->
                val list = ok["pages"]!!.jsonArray
                "${list.size} pages, first has imageUrl ${list.firstOrNull()?.jsonObject?.get("imageUrl") != null}"
            } ?: continue
            val pageList = pages["pages"] as JsonArray
            for ((index, page) in pageList.take(if (readPages) 3 else 1).withIndex()) {
                val destination = File(images, "$id-$index.img")
                try {
                    val fetched = step("pageImage", "source.pageImage", { mapOf("page" to page, "destination" to JsonPrimitive(destination.path)) }) { ok ->
                        "${ok["bytes"]} bytes ${ok["contentType"]?.jsonPrimitive?.contentOrNull ?: ""}; file exists ${destination.exists()}"
                    }
                    if (readPages && fetched != null) {
                        val start = System.nanoTime()
                        val image = BitmapFactory.decodeFile(destination.path)
                        val result = if (image == null) buildJsonObject { put("error", "unreadableImage") } else null
                        val detail = if (image == null) "unreadableImage" else "${image.width}x${image.height}"
                        image?.recycle()
                        note(jar, source, "pageRead", result, "page ${index + 1}: $detail", (System.nanoTime() - start) / 1_000_000)
                    }
                } finally {
                    destination.delete()
                }
            }
        }
        call("extension.unload", buildJsonObject { put("packageName", loaded["ok"]!!.jsonObject["extension"]!!.jsonObject["packageName"]!!.jsonPrimitive.content) })
        return !abandoned
    }
}
