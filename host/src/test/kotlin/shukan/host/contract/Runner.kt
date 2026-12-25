// SPDX-License-Identifier: MPL-2.0
package shukan.host.contract

import android.content.ContextWrapper
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrl
import okio.buffer
import okio.sink
import okio.source
import uy.kohesive.injekt.api.get
import shukan.host.Bridge
import shukan.host.attachSourcePreferences
import shukan.host.network.HttpTransport
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import kotlin.concurrent.thread
import kotlin.system.exitProcess

/*
 * The bridge contract tests (docs/bridge-contract.md section 8), as a plain program:
 *
 *     RunnerKt <test-extension.jar> <fixtures-directory> [--record]
 *
 * 1. Every `NN-name.request.json` in the fixtures directory is sent to `Bridge.call`, in order,
 *    and the answer must equal `NN-name.response.json`. In both files `${BASE}`, `${JAR}`,
 *    `${DATA}` and `${DEST}` stand for this run's server address, test extension jar, data
 *    folder and image folder. `elapsedMs` is ignored, and so are the `message` and `exception`
 *    texts of errors and the Java version `host.init` reports (only the code and the other fields count).
 *    Before they run, three altered copies of the (signed) test extension are written into the data
 *    folder for the `extension.inspect` fixtures: `unsigned.jar`, `altered.jar`, `extra-entry.jar`.
 * 2. A few checks that cannot be written as one request and one answer: overlapping calls,
 *    cancelling, a repeated id, files left on disk.
 *
 * `--record` writes the answers into the response files instead of comparing; they are then
 * reviewed against the contract by hand. Exit code 0 means every check passed.
 */

private val pretty = Json { prettyPrint = true }
private val png = TestServer.PNG

private var failures = 0
private var checks = 0

internal fun check(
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

private fun normalize(response: JsonObject): JsonObject =
    JsonObject(
        response
            .filterKeys { it != "elapsedMs" }
            .mapValues { (key, value) ->
                if (key == "error" && value is JsonObject) {
                    JsonObject(value.mapValues { (k, v) -> if (k == "stack") JsonArray(listOf(JsonPrimitive("*"))) else if (k == "message" || k == "exception") JsonPrimitive("*") else v })
                } else if (key == "ok" && value is JsonObject && "java" in value) {
                    // host.init reports the Java version, which differs between VMs.
                    JsonObject(value.mapValues { (k, v) -> if (k == "java") JsonPrimitive("*") else v })
                } else {
                    value
                }
            },
    )

fun main(args: Array<String>) {
    val jar = File(args[0]).canonicalFile
    val fixtures = File(args[1])
    val record = "--record" in args
    val dataDirectory = Files.createTempDirectory("shukan-contract-data").toFile()
    val destination = Files.createTempDirectory("shukan-contract-images").toFile()
    writeJarCopies(jar, dataDirectory)

    TestServer().use { server ->
        // The test extension (in its own jar, not on this classpath) reads its server address from here.
        System.setProperty("shukan.contract.baseUrl", server.baseUrl)
        val placeholders =
            linkedMapOf(
                "\${BASE}" to server.baseUrl,
                "\${JAR}" to jar.path,
                "\${DATA}" to dataDirectory.path,
                "\${DEST}" to destination.path,
            )

        val transport = if (HttpTransport.urlSessionEnabled()) "URLSession" else "Java sockets"
        println("Fixtures in $fixtures (java ${System.getProperty("java.vm.name")} ${System.getProperty("java.version")}, $transport)")
        val requests = fixtures.listFiles { f -> f.name.endsWith(".request.json") }!!.sortedBy { it.name }
        check("there are fixtures", requests.isNotEmpty())
        for (requestFile in requests) {
            val name = requestFile.name.removeSuffix(".request.json")
            val responseFile = File(fixtures, "$name.response.json")
            var requestText = requestFile.readText()
            placeholders.forEach { (key, value) -> requestText = requestText.replace(key, value) }
            val observePageImage = !record && name == "24-page-image"
            val pageRoute = java.util.concurrent.atomic.AtomicReference<String>()
            if (observePageImage) HttpTransport.imageRouteObserver = { _, route -> pageRoute.set(route) }
            val actual = try {
                Json.parseToJsonElement(Bridge.call(requestText)).jsonObject
            } finally {
                if (observePageImage) HttpTransport.imageRouteObserver = null
            }
            if (observePageImage) {
                val expectedRoute = if (HttpTransport.urlSessionEnabled()) "urlsession" else "java"
                check("source.pageImage uses $expectedRoute for an eligible image", pageRoute.get() == expectedRoute) {
                    "route: ${pageRoute.get()}"
                }
            }
            if (record) {
                var text = pretty.encodeToString(JsonObject.serializer(), JsonObject(actual.filterKeys { it != "elapsedMs" })) + "\n"
                placeholders.forEach { (key, value) -> text = text.replace(value, key) }
                responseFile.writeText(text)
                println("  recorded $name")
                continue
            }
            if (!responseFile.isFile) {
                check(name, false) { "no ${responseFile.name}" }
                continue
            }
            var expectedText = responseFile.readText()
            placeholders.forEach { (key, value) -> expectedText = expectedText.replace(key, value) }
            val expected = Json.parseToJsonElement(expectedText).jsonObject
            check(name, normalize(actual) == normalize(expected)) {
                "expected: ${pretty.encodeToString(JsonObject.serializer(), normalize(expected))}\nactual:   ${pretty.encodeToString(JsonObject.serializer(), normalize(actual))}"
            }
        }

        if (!record) {
            extraChecks(server, jar, dataDirectory, destination, fixtures)
            val apk = runCatching { checkApkConversion(jar) }
            check("APK v1/v2 trust, conversion, cache and installed integrity", apk.isSuccess) {
                apk.exceptionOrNull()?.stackTraceToString().orEmpty()
            }
        }
        if (HttpTransport.urlSessionRequested) {
            // -Dshukan.httpTransport=urlsession (contract-tests.sh's second pass): the same answers must
            // have come through URLSession, not through Java's sockets.
            val exchanges = HttpTransport.urlSessionExchanges.get()
            check("the fixtures' requests went through URLSession ($exchanges exchanges)", exchanges > 20) { "$exchanges" }
        }
    }

    println(if (failures == 0) "\nALL OK ($checks checks)" else "\n$failures of $checks checks FAILED")
    exitProcess(if (failures == 0) 0 else 1)
}

/**
 * Copies of the signed test extension that `extension.inspect` must tell apart: one without its
 * signature, one with a class changed after signing, and one with a class added after signing.
 */
private fun writeJarCopies(
    jar: File,
    folder: File,
) {
    fun copy(
        name: String,
        keep: (String) -> Boolean = { true },
        change: (String, ByteArray) -> ByteArray = { _, bytes -> bytes },
        extra: Pair<String, ByteArray>? = null,
    ) {
        ZipFile(jar).use { source ->
            ZipOutputStream(File(folder, name).outputStream()).use { out ->
                for (entry in source.entries()) {
                    if (!keep(entry.name)) continue
                    out.putNextEntry(ZipEntry(entry.name))
                    out.write(change(entry.name, source.getInputStream(entry).use { it.readBytes() }))
                    out.closeEntry()
                }
                extra?.let { (path, bytes) ->
                    out.putNextEntry(ZipEntry(path))
                    out.write(bytes)
                    out.closeEntry()
                }
            }
        }
    }
    val firstClass = ZipFile(jar).use { zip -> zip.entries().toList().first { it.name.endsWith(".class") }.name }
    copy("unsigned.jar", keep = { !it.startsWith("META-INF/") || it == "META-INF/MANIFEST.MF" })
    copy("altered.jar", change = { path, bytes -> if (path == firstClass) bytes + 0 else bytes })
    copy("extra-entry.jar", extra = "shukan/contracttest/Added.class" to ByteArray(16))
}

private var nextId = 0

private fun request(
    method: String,
    args: JsonObject,
    id: String = "x-${nextId++}",
): String = buildJsonObject {
    put("id", id)
    put("method", method)
    put("args", args)
}.toString()

internal fun call(
    method: String,
    args: JsonObject,
    id: String = "x-${nextId++}",
): JsonObject = Json.parseToJsonElement(Bridge.call(request(method, args, id))).jsonObject

internal fun errorCode(response: JsonObject): String? = response["error"]?.jsonObject?.get("code")?.jsonPrimitive?.content

private fun extraChecks(
    server: TestServer,
    jar: File,
    dataDirectory: File,
    destination: File,
    fixtures: File,
) {
    println("Extra checks")
    // The fixtures may have unloaded the extension; loading again is harmless.
    call("host.init", buildJsonObject { put("dataDirectory", dataDirectory.path); put("contractVersion", 1) })
    val loaded = call("extension.load", buildJsonObject { put("jar", jar.path) })["ok"]!!.jsonObject
    val sourceId = loaded["sources"]!!.jsonArray[0].jsonObject["id"]!!.jsonPrimitive.content

    fun mangaUpdate(
        seriesId: String,
        id: String = "x-${nextId++}",
    ): String =
        request(
            "source.mangaUpdate",
            buildJsonObject {
                put("sourceId", sourceId)
                put("manga", buildJsonObject { put("url", "/series/$seriesId"); put("title", seriesId); put("memo", buildJsonObject { put("token", "t-$seriesId") }) })
                put("fetchChapters", false)
            },
            id,
        )

    // Two calls that each wait 600 ms on the server must overlap.
    val results = arrayOfNulls<String>(2)
    val started = System.nanoTime()
    val workers = (0..1).map { i -> thread { results[i] = Bridge.call(mangaUpdate("delay", "overlap-$i")) } }
    workers.forEach { it.join() }
    val overlapMs = (System.nanoTime() - started) / 1_000_000
    check("two calls overlap (took $overlapMs ms for 2 x 600 ms)", overlapMs < 1100 && results.all { it?.contains("\"ok\"") == true }) { results.joinToString("\n") }

    // host.cancel stops a call that is waiting on a slow server.
    var cancelled: JsonObject? = null
    val cancelStarted = System.nanoTime()
    val slow = thread { cancelled = Json.parseToJsonElement(Bridge.call(mangaUpdate("slow", "to-cancel"))).jsonObject }
    Thread.sleep(400)
    val cancelAnswer = call("host.cancel", buildJsonObject { put("target", "to-cancel") })
    slow.join(4000)
    val cancelMs = (System.nanoTime() - cancelStarted) / 1_000_000
    check("host.cancel reports it found the call", cancelAnswer["ok"]?.jsonObject?.get("cancelled")?.jsonPrimitive?.content == "true") { cancelAnswer.toString() }
    check("a cancelled call returns \"cancelled\" quickly ($cancelMs ms, the server would take 5000)", cancelled?.let { errorCode(it) } == "cancelled" && cancelMs < 3000) { cancelled.toString() }

    // An id that is already in flight is refused.
    var first: JsonObject? = null
    val firstCall = thread { first = Json.parseToJsonElement(Bridge.call(mangaUpdate("slow", "same-id"))).jsonObject }
    Thread.sleep(400)
    val second = call("source.popular", buildJsonObject { put("sourceId", sourceId); put("page", 1) }, "same-id")
    check("a repeated id is refused", errorCode(second) == "invalidArguments" && second["error"]!!.jsonObject["argument"]?.jsonPrimitive?.content == "id") { second.toString() }
    call("host.cancel", buildJsonObject { put("target", "same-id") })
    firstCall.join(4000)
    check("the first call with that id was not disturbed by the refusal", first?.let { errorCode(it) } == "cancelled") { first.toString() }

    // The deadline uses the same cancellation path, without waiting for the slow server.
    val timeoutProperty = "shukan.callTimeoutMs"
    val previousTimeout = System.getProperty(timeoutProperty)
    val expired = try {
        System.setProperty(timeoutProperty, "700")
        Json.parseToJsonElement(Bridge.call(mangaUpdate("slow", "to-expire"))).jsonObject
    } finally {
        if (previousTimeout == null) System.clearProperty(timeoutProperty)
        else System.setProperty(timeoutProperty, previousTimeout)
    }
    check("the configured deadline returns a timeout before the server answers", errorCode(expired) == "timeout" &&
        expired["elapsedMs"]!!.jsonPrimitive.content.toLong() in 600..3000) { expired.toString() }
    val retried = Json.parseToJsonElement(Bridge.call(mangaUpdate("alpha", "to-expire"))).jsonObject
    check("a timed-out request releases its id and the bridge can serve a new request", "ok" in retried) { retried.toString() }

    val stalledImage = File(destination, "stalled.png")
    val partialImage = File(stalledImage.path + ".tmp")
    val receivedHeaders = AtomicBoolean()
    HttpTransport.imageRouteObserver = { name, _ -> if (name == stalledImage.name) receivedHeaders.set(true) }
    val stalled = try {
        System.setProperty(timeoutProperty, "1000")
        call("source.pageImage", buildJsonObject {
            put("sourceId", sourceId)
            put("page", buildJsonObject { put("index", 0); put("url", ""); put("imageUrl", "${server.baseUrl}/img/slow.png") })
            put("destination", stalledImage.path)
        })
    } finally {
        HttpTransport.imageRouteObserver = null
        if (previousTimeout == null) System.clearProperty(timeoutProperty)
        else System.setProperty(timeoutProperty, previousTimeout)
    }
    val cleanupDeadline = System.nanoTime() + 2_000_000_000L
    while (partialImage.exists() && System.nanoTime() < cleanupDeadline) Thread.sleep(20)
    check("a stalled response body times out and releases its partial image",
        receivedHeaders.get() && errorCode(stalled) == "timeout" && !stalledImage.exists() && !partialImage.exists()) {
        "headers received: ${receivedHeaders.get()}, partial file: ${partialImage.exists()}, $stalled"
    }

    // A request that is not even JSON still gets a JSON answer, without an id.
    val garbage = Json.parseToJsonElement(Bridge.call("this is not json")).jsonObject
    check("garbage request gives invalidArguments and no id", errorCode(garbage) == "invalidArguments" && "id" !in garbage) { garbage.toString() }

    // The native transport passes bytes: characters outside the Basic Multilingual Plane (an
    // emoji) must survive the trip in both directions.
    val emojiRequest = request("source.search", buildJsonObject { put("sourceId", sourceId); put("page", 1); put("query", "\uD83C\uDF8C \u9031\u520A") })
    val emojiAnswer = Json.parseToJsonElement(String(Bridge.callUtf8(emojiRequest.toByteArray(Charsets.UTF_8)), Charsets.UTF_8)).jsonObject
    val echoed = emojiAnswer["ok"]?.jsonObject?.get("mangas")?.jsonArray?.firstOrNull()?.jsonObject?.get("title")?.jsonPrimitive?.content
    check("an emoji in a request reaches the extension intact (callUtf8)", echoed?.contains("q=%F0%9F%8E%8C%20%E9%80%B1%E5%88%8A") == true) { emojiAnswer.toString() }

    // Files: written whole, and nothing half-written is left behind.
    val image = File(destination, "extra-page.png")
    val saved = call("source.pageImage", buildJsonObject {
        put("sourceId", sourceId)
        put("page", buildJsonObject { put("index", 0); put("url", ""); put("imageUrl", "${server.baseUrl}/img/0.png") })
        put("destination", image.path)
    })
    check("pageImage writes the exact bytes", image.isFile && image.readBytes().contentEquals(png) && saved["ok"]?.jsonObject?.get("bytes")?.jsonPrimitive?.content == png.size.toString()) { saved.toString() }
    // Cloudflare answers in zstd whenever the Accept-Encoding header merely contains the word, even
    // as "x-zstd-unavailable" (found on a real site in M3d). Extensions advertise the name of the
    // stand-in `Zstd`, and the host cannot read zstd, so the name must not contain the word.
    check("the stand-in Zstd's encoding name does not contain \"zstd\" (${okhttp3.zstd.Zstd.encoding})", !okhttp3.zstd.Zstd.encoding.contains("zstd", ignoreCase = true)) { okhttp3.zstd.Zstd.encoding }
    val missing = File(destination, "missing.png")
    val failed = call("source.fetchUrl", buildJsonObject { put("sourceId", sourceId); put("url", "${server.baseUrl}/no-such-file.png"); put("destination", missing.path) })
    check("a failed download is an http error and leaves no file", errorCode(failed) == "http" && !missing.exists() && !File(missing.path + ".tmp").exists()) { failed.toString() }
    // An answer too large for an image ends the request instead of filling the storage.
    val tooLarge = File(destination, "too-large.png")
    for (path in listOf("huge", "endless")) {
        val refused = call("source.fetchUrl", buildJsonObject { put("sourceId", sourceId); put("url", "${server.baseUrl}/img/$path.png"); put("destination", tooLarge.path) })
        check("an image of $path size is a network error and leaves no file",
            errorCode(refused) == "network" && !tooLarge.exists() && !File(tooLarge.path + ".tmp").exists()) { refused.toString() }
    }
    check("no .tmp files are left in the image folder", destination.walkTopDown().none { it.name.endsWith(".tmp") }) { destination.walkTopDown().joinToString("\n") }

    // extension.load checks the signature too, so an altered jar is never loaded.
    val alteredLoad = call("extension.load", buildJsonObject { put("jar", File(dataDirectory, "altered.jar").path) })
    check("extension.load refuses an altered jar", errorCode(alteredLoad) == "extensionInvalid") { alteredLoad.toString() }

    edgeChecks(server, jar, dataDirectory, destination)
    retirementChecks(jar, dataDirectory)
    realJarChecks(File(fixtures, "../../build/extensions").canonicalFile)
    shimChecks()

    // Per-extension settings set during fixtures 45-48 are persisted on disk and take effect
    // on subsequent source calls (e.g. ContractJapaneseSource's baseUrl uses server_url).
    val prefsFile = File(dataDirectory, "shared_prefs/source_1300249808788008133.json")
    check("source preferences are saved under dataDirectory/shared_prefs", prefsFile.isFile && prefsFile.readText().contains("https://comics.example.org"))
    val jaUrl = call("source.mangaUrl", buildJsonObject {
        put("sourceId", "1300249808788008133")
        put("manga", buildJsonObject { put("url", "/series/alpha"); put("title", "Alpha"); put("memo", buildJsonObject { put("token", "t-alpha") }) })
    })
    check("saved server_url takes effect on source calls", jaUrl["ok"]?.jsonObject?.get("url")?.jsonPrimitive?.content == "https://comics.example.org/series/alpha?token=t-alpha") { jaUrl.toString() }

    // JsonArray import is used by the helpers above.
    check("sources are listed", loaded["sources"] is JsonArray)
}


/**
 * `extension.unload` with `retiredJar` (bridge-contract.md section 5): the fence an update or a
 * removal puts on the old jar, so a load handed over before it can never publish the sources of an
 * extension the installer has removed. Load and unload share one lock, so the two orders a stale
 * load can take relative to the retirement are run one after the other here. Each step uses its
 * own byte-for-byte copy of the signed test jar at its own path (a path, not the contents, is what
 * is retired), and the test jar itself is never retired.
 */
private fun retirementChecks(
    jar: File,
    folder: File,
) {
    val packageName = "shukan.contracttest"
    fun copy(name: String) = File(folder, name).also { jar.copyTo(it, overwrite = true) }.path
    fun load(path: String) = call("extension.load", buildJsonObject { put("jar", path) })
    fun unload(retired: String?) =
        call("extension.unload", buildJsonObject { put("packageName", packageName); retired?.let { put("retiredJar", it) } })
    fun unloaded(answer: JsonObject) = answer["ok"]?.jsonObject?.get("unloaded")?.jsonPrimitive?.content
    fun firstSource(answer: JsonObject) = answer["ok"]!!.jsonObject["sources"]!!.jsonArray[0].jsonObject["id"]!!.jsonPrimitive.content
    fun popular(sourceId: String) = call("source.popular", buildJsonObject { put("sourceId", sourceId); put("page", 1) })

    // Unload first, stale load after: the retired jar is refused even though nothing was loaded
    // and the file is still there, and no source appears.
    val stale = copy("retire-stale.jar")
    val sourceId = firstSource(load(jar.path))
    check("unload with retiredJar retires a jar that is not loaded and leaves the loaded one", unloaded(unload(stale)) == "false" && "ok" in popular(sourceId))
    val staleLoad = load(stale)
    check("a stale load of a retired jar is refused (file still present)", errorCode(staleLoad) == "extensionInvalid") { staleLoad.toString() }
    check("the refused load did not replace the loaded extension", "ok" in popular(sourceId))
    // The same retired path written through another spelling is still the same file.
    val respelled = File(File(folder, "."), "retire-stale.jar").path
    check("a retired jar is refused under another spelling of its path", errorCode(load(respelled)) == "extensionInvalid")

    // Load first, unload after: the retirement unloads exactly that jar, and it stays refused.
    val old = copy("retire-old.jar")
    val oldSource = firstSource(load(old))
    check("unload with retiredJar unloads the extension loaded from that jar", unloaded(unload(old)) == "true")
    check("its sources are gone", errorCode(popular(oldSource)) == "sourceNotFound")
    check("and a later load of the retired jar is refused", errorCode(load(old)) == "extensionInvalid")

    // A different (replacement) jar loaded for the package is never unloaded by retiring another path.
    val replacement = copy("retire-new.jar")
    val previous = copy("retire-previous.jar")
    val newSource = firstSource(load(replacement))
    check("retiring another jar does not unload the replacement", unloaded(unload(previous)) == "false" && "ok" in popular(newSource))
    check("the replacement jar can still be loaded (not retired with the other)", "ok" in load(replacement))

    // Earlier callers send no retiredJar: plain unload, and the same jar loads again.
    check("unload without retiredJar unloads whatever jar is loaded", unloaded(unload(null)) == "true" && errorCode(popular(newSource)) == "sourceNotFound")
    check("after a plain unload the same jar loads again", "ok" in load(replacement))
    check("unload with retiredJar must be a string", errorCode(call("extension.unload", buildJsonObject { put("packageName", packageName); put("retiredJar", 1) })) == "invalidArguments")

    // Leave the test jar loaded, as before these checks.
    unload(null)
    load(jar.path)
}

/**
 * The real extension jars kept from M3d's compatibility sweep, if this checkout has them (`build/`
 * is not in git): every one must inspect as signed, all by the same key (they come from one
 * repository), with a versionCode. Offline.
 */
private fun realJarChecks(folder: File) {
    val jars = folder.walkTopDown().filter { it.isFile && it.name.endsWith(".jar") && it.parentFile.name != "test-extension" }.toList()
    if (jars.isEmpty()) return
    println("Real extension jars")
    val keys = HashMap<String, Int>()
    val wrong =
        jars.filter { jar ->
            val info = call("extension.inspect", buildJsonObject { put("jar", jar.path) })["ok"]?.jsonObject
            val key = info?.get("signingKey")?.jsonPrimitive?.content
            if (key != null) keys.merge(key, 1, Int::plus)
            key == null || info["versionCode"] == null
        }
    check("all ${jars.size} real jars inspect as signed, with a versionCode", wrong.isEmpty()) { wrong.take(10).joinToString("\n") }
    check("they are all signed by the same key", keys.size == 1) { keys.entries.joinToString("\n") { "${it.key.take(16)}…: ${it.value}" } }
}

/** android.icu collation, search and word status, the way extensions use them for text search. */
private fun icuChecks() {
    val collator = android.icu.text.Collator.getInstance() as android.icu.text.RuleBasedCollator
    collator.strength = android.icu.text.Collator.PRIMARY
    collator.decomposition = android.icu.text.Collator.CANONICAL_DECOMPOSITION
    check("icu Collator.getInstance is a RuleBasedCollator", collator.strength == android.icu.text.Collator.PRIMARY)
    check("icu collator at primary strength ignores case and accents", collator.equals("Cafe", "café") && collator.compare("a", "b") < 0)
    check("icu collator does not ignore spaces or hyphens, as java.text does", !collator.equals("a b", "ab") && !collator.equals("a-b", "ab") && collator.equals("a­b", "ab"))
    collator.strength = android.icu.text.Collator.SECONDARY
    check("icu collator at secondary strength ignores case but not accents", collator.equals("Cafe", "cafe") && !collator.equals("cafe", "café"))
    collator.strength = android.icu.text.Collator.PRIMARY
    collator.setCaseLevel(true)
    check("icu collator case level makes primary strength notice case, not accents", !collator.equals("cafe", "Cafe") && collator.equals("cafe", "café"))
    collator.setCaseLevel(false)
    collator.strength = android.icu.text.Collator.PRIMARY

    val search = android.icu.text.StringSearch("cafe", java.text.StringCharacterIterator("Un Café et un CAFE, deux cafes"), collator)
    val found = generateSequence(search.first()) { search.next().takeIf { it != android.icu.text.StringSearch.DONE } }.toList()
    check("icu StringSearch finds matches ignoring case and accents", found == listOf(3, 14, 25)) { found.toString() }
    check("icu StringSearch reports the matched text", run { search.first(); search.matchedText == "Café" })
    search.setPattern("zzz")
    check("icu StringSearch returns DONE when there is no match", search.first() == android.icu.text.StringSearch.DONE)
    val overlapping = android.icu.text.StringSearch("aa", java.text.StringCharacterIterator("aaaa"), collator)
    check("icu StringSearch does not overlap by default", generateSequence(overlapping.first()) { overlapping.next().takeIf { it != -1 } }.toList() == listOf(0, 2))
    overlapping.setOverlapping(true)
    check("icu StringSearch overlaps when asked", generateSequence(overlapping.first()) { overlapping.next().takeIf { it != -1 } }.toList() == listOf(0, 1, 2))

    val words = android.icu.text.BreakIterator.getWordInstance().apply { setText(java.text.StringCharacterIterator("ab 12, あい 漢字")) }
    val statuses = mutableListOf<Int>()
    words.first()
    while (words.next() != android.icu.text.BreakIterator.DONE) statuses += words.ruleStatus
    check("icu BreakIterator rule status tells letters, numbers, kana and ideographs from the rest", statuses.filter { it != 0 }.toSet() == setOf(200, 100, 300, 400)) { statuses.toString() }
    check("icu Normalizer2 NFKC casefold folds case and width", android.icu.text.Normalizer2.getNFKCCasefoldInstance().normalize("ＡBC") == "abc")

    // Collation details found by comparing with ICU itself.
    val folding = android.icu.text.Normalizer2.getNFKCCasefoldInstance()
    check("NFKC casefold folds a final sigma to sigma", folding.normalize("ΟΣ") == "οσ")
    check("NFKC casefold keeps the dotless i and folds sharp s", folding.normalize("ı") == "ı" && folding.normalize("ß") == "ss")
    check("NFKC casefold removes default-ignorable characters", folding.normalize("a­b​c") == "abc")

    val punctuation = android.icu.text.Collator.getInstance() as android.icu.text.RuleBasedCollator
    punctuation.strength = android.icu.text.Collator.PRIMARY
    check("icu collator keeps the position of spaces: a bc is not ab c", !punctuation.equals("a bc", "ab c") && !punctuation.equals("a-bc", "ab-c") && punctuation.equals("a bc", "A bc"))
    check("icu collator sorts a space before letters", punctuation.compare("a b", "ab") < 0)

    val secondary = android.icu.text.Collator.getInstance() as android.icu.text.RuleBasedCollator
    secondary.strength = android.icu.text.Collator.SECONDARY
    check("icu StringSearch at secondary strength does not find cafe in an accented word", android.icu.text.StringSearch("cafe", java.text.StringCharacterIterator("café"), secondary).first() == android.icu.text.StringSearch.DONE &&
        android.icu.text.StringSearch("cafe", java.text.StringCharacterIterator("café"), secondary).first() == android.icu.text.StringSearch.DONE)
    val accented = android.icu.text.StringSearch("cafe", java.text.StringCharacterIterator("café!"), collator)
    check("icu StringSearch at primary strength takes the accent into the match", accented.first() == 0 && accented.matchLength == 5)

    val shy = "a" + "­".repeat(20) + "b"
    val inside = android.icu.text.StringSearch("ab", java.text.StringCharacterIterator(shy), android.icu.text.Collator.getInstance() as android.icu.text.RuleBasedCollator)
    check("icu StringSearch matches across ignorable characters of any number", inside.first() == 0 && inside.matchLength == 22) { "${inside.matchStart} ${inside.matchLength}" }

    val started = System.nanoTime()
    val slow = android.icu.text.StringSearch("a".repeat(80) + "b", java.text.StringCharacterIterator("a".repeat(4000)), collator)
    val slowResult = slow.first()
    val tookMs = (System.nanoTime() - started) / 1_000_000
    check("icu StringSearch is linear: 80 a's and b in 4000 a's finds nothing quickly", slowResult == android.icu.text.StringSearch.DONE && tookMs < 2000) { "$slowResult in $tookMs ms" }

    val shifted = android.icu.text.StringSearch("b", java.text.StringCharacterIterator("xxabcxx", 2, 5, 2), collator)
    check("icu StringSearch reports offsets in the iterator's own numbering", shifted.first() == 3 && shifted.matchedText == "b")

    val spans = android.icu.text.BreakIterator.getWordInstance().apply { setText("abc 12") }
    check("icu BreakIterator rule status describes the segment ending at the current boundary", run {
        val a = spans.following(0) == 3 && spans.ruleStatus == 200
        spans.last()
        val b = spans.previous() == 4 && spans.ruleStatus == 0
        spans.first()
        val c = spans.next(3) == 6 && spans.ruleStatus == 100
        val d = spans.isBoundary(3) && spans.ruleStatus == 200
        spans.first()
        val e = spans.ruleStatus == 0
        a && b && c && d && e
    })
    val part = android.icu.text.BreakIterator.getWordInstance().apply { setText(java.text.StringCharacterIterator("xxabcxx", 2, 5, 2)) }
    check("icu BreakIterator keeps a CharacterIterator's begin and end", part.first() == 2 && part.next() == 5 && part.next() == android.icu.text.BreakIterator.DONE && part.following(2) == 5)
}

/** The androidx.preference stand-ins: values are read and written through SharedPreferences. */
private fun preferenceChecks() {
    val context = shukan.host.HostApplication(Files.createTempDirectory("shukan-preference-checks").toFile())

    // SwitchPreferenceCompat: the default applies before anything is stored, and a stored
    // value wins over the default.
    val switchPrefs = shukan.host.MemorySharedPreferences()
    val switch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "switch"
        setDefaultValue(true)
        setSharedPreferences(switchPrefs)
        setSummaryOn("on")
        setSummaryOff("off")
    }
    check("SwitchPreferenceCompat starts at its default value", switch.isChecked)
    check("SwitchPreferenceCompat summary follows the checked state", switch.summary == "on") { switch.summary.toString() }
    switch.setChecked(false)
    check("SwitchPreferenceCompat writes its checked state to SharedPreferences", !switchPrefs.getBoolean("switch", true) && !switch.isChecked)
    check("SwitchPreferenceCompat summary follows the unchecked state", switch.summary == "off") { switch.summary.toString() }
    val storedSwitchPrefs = shukan.host.MemorySharedPreferences().apply { edit().putBoolean("switch", true).apply() }
    val storedSwitch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "switch"
        setDefaultValue(false)
        setSharedPreferences(storedSwitchPrefs)
    }
    check("SwitchPreferenceCompat reads its checked state from SharedPreferences", storedSwitch.isChecked)

    // CheckBoxPreference shares the two-state behaviour.
    val checkBoxPrefs = shukan.host.MemorySharedPreferences()
    val checkBox = androidx.preference.CheckBoxPreference(context).apply {
        key = "checkbox"
        setSharedPreferences(checkBoxPrefs)
    }
    check("CheckBoxPreference starts unchecked", !checkBox.isChecked)
    checkBox.setChecked(true)
    check("CheckBoxPreference writes its checked state to SharedPreferences", checkBoxPrefs.getBoolean("checkbox", false) && checkBox.isChecked)

    // Setters do not ask the change listener (AndroidX: they update and persist directly, so
    // a listener that itself calls a setter cannot recurse). callChangeListener is the public
    // check a caller makes before a user change, and it returns the listener's veto.
    val listenerPrefs = shukan.host.MemorySharedPreferences()
    var switchListenerCalls = 0
    var switchListenerAllows = false
    val listenedSwitch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "listened"
        setSharedPreferences(listenerPrefs)
        setOnPreferenceChangeListener { _, _ -> switchListenerCalls++; switchListenerAllows }
    }
    listenedSwitch.setChecked(true)
    check("setChecked does not call the change listener but updates and persists", switchListenerCalls == 0 && listenedSwitch.isChecked && listenerPrefs.getBoolean("listened", false))
    check("callChangeListener returns the listener's veto", !listenedSwitch.callChangeListener(false) && switchListenerCalls == 1)
    switchListenerAllows = true
    check("callChangeListener returns the listener's approval", listenedSwitch.callChangeListener(true) && switchListenerCalls == 2)
    check("callChangeListener with no listener allows the change", androidx.preference.SwitchPreferenceCompat(context).callChangeListener(true))
    var textListenerCalls = 0
    val listenedText = androidx.preference.EditTextPreference(context).apply {
        key = "listened-text"
        setDefaultValue("kept")
        setSharedPreferences(listenerPrefs)
        setOnPreferenceChangeListener { _, _ -> textListenerCalls++; false }
    }
    listenedText.text = "changed"
    check("setText does not call the change listener but updates and persists", textListenerCalls == 0 && listenedText.text == "changed" && listenerPrefs.getString("listened-text", null) == "changed")
    check("callChangeListener on a text preference returns the listener's veto", !listenedText.callChangeListener("other") && textListenerCalls == 1)
    var listListenerCalls = 0
    val listenedList = androidx.preference.ListPreference(context).apply {
        key = "listened-list"
        setSharedPreferences(listenerPrefs)
        setOnPreferenceChangeListener { _, _ -> listListenerCalls++; false }
    }
    listenedList.setValue("picked")
    check("setValue does not call the change listener but updates and persists", listListenerCalls == 0 && listenedList.value == "picked" && listenerPrefs.getString("listened-list", null) == "picked")
    var multiListenerCalls = 0
    val listenedMulti = androidx.preference.MultiSelectListPreference(context).apply {
        key = "listened-multi"
        setSharedPreferences(listenerPrefs)
        setOnPreferenceChangeListener { _, _ -> multiListenerCalls++; false }
    }
    listenedMulti.setValues(setOf("picked"))
    check("setValues does not call the change listener but updates and persists", multiListenerCalls == 0 && listenedMulti.values == setOf("picked") && listenerPrefs.getStringSet("listened-multi", null) == setOf("picked"))

    // EditTextPreference: text through SharedPreferences, dialog title and message kept.
    val textPrefs = shukan.host.MemorySharedPreferences()
    val bindListener = androidx.preference.EditTextPreference.OnBindEditTextListener { }
    val editText = androidx.preference.EditTextPreference(context).apply {
        key = "text"
        setDefaultValue("default")
        setSharedPreferences(textPrefs)
        setDialogTitle("Title")
        setDialogMessage("Message")
        setOnBindEditTextListener(bindListener)
    }
    check("EditTextPreference starts at its default text", editText.text == "default")
    editText.text = "typed"
    check("EditTextPreference writes its text to SharedPreferences", textPrefs.getString("text", null) == "typed" && editText.text == "typed")
    check("EditTextPreference keeps its dialog title and message", editText.dialogTitle == "Title" && editText.dialogMessage == "Message")
    check("EditTextPreference keeps its bind listener", editText.onBindEditTextListener === bindListener)

    // MultiSelectListPreference: choices and values through SharedPreferences.
    val multiPrefs = shukan.host.MemorySharedPreferences()
    val multi = androidx.preference.MultiSelectListPreference(context).apply {
        key = "multi"
        setDefaultValue(setOf("a"))
        setEntries(arrayOf<CharSequence>("A", "B"))
        setEntryValues(arrayOf<CharSequence>("a", "b"))
        setSharedPreferences(multiPrefs)
        setDialogTitle("Choose")
    }
    check("MultiSelectListPreference starts at its default values", multi.values == setOf("a")) { multi.values.toString() }
    multi.setValues(setOf("b"))
    check("MultiSelectListPreference writes its values to SharedPreferences", multiPrefs.getStringSet("multi", null) == setOf("b") && multi.values == setOf("b"))
    check("MultiSelectListPreference keeps its entries, entry values and dialog title", multi.entries.toList() == listOf("A", "B") && multi.entryValues.toList() == listOf("a", "b") && multi.dialogTitle == "Choose")
    check("MultiSelectListPreference finds a value's index", multi.findIndexOfValue("b") == 1 && multi.findIndexOfValue("z") == -1)

    // ListPreference follows the same rules.
    val listPrefs = shukan.host.MemorySharedPreferences()
    val list = androidx.preference.ListPreference(context).apply {
        key = "list"
        setDefaultValue("a")
        setSharedPreferences(listPrefs)
    }
    check("ListPreference starts at its default value", list.value == "a")
    list.setValue("other")
    check("ListPreference writes its value to SharedPreferences", listPrefs.getString("list", null) == "other" && list.value == "other")

    // Without preferences attached, a preference keeps its value in memory only and never
    // touches the app-wide default preferences file.
    val unattached = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "unattached"
        setDefaultValue(false)
    }
    unattached.setChecked(true)
    val defaultPrefs = context.getSharedPreferences(context.packageName + "_preferences", android.content.Context.MODE_PRIVATE)
    check("an unattached preference keeps its value in memory only", unattached.isChecked && unattached.sharedPreferences == null && !defaultPrefs.contains("unattached"))

    // Attachment initialises from the store: a stored value is loaded, and with an empty
    // store the default becomes the value and is persisted. setDefaultValue alone never writes.
    val attachPrefs = shukan.host.MemorySharedPreferences()
    val attachingSwitch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "attaching"
        setDefaultValue(true)
    }
    check("setDefaultValue does not write before attachment", !attachPrefs.contains("attaching"))
    attachingSwitch.setSharedPreferences(attachPrefs)
    check("attachment to an empty store persists the default", attachingSwitch.isChecked && attachPrefs.getBoolean("attaching", false))
    val attachTextPrefs = shukan.host.MemorySharedPreferences()
    val attachingText = androidx.preference.EditTextPreference(context).apply {
        key = "attaching-text"
        setDefaultValue("from-default")
        setSharedPreferences(attachTextPrefs)
    }
    check("attachment to an empty store persists a text default", attachingText.text == "from-default" && attachTextPrefs.getString("attaching-text", null) == "from-default")
    val attachListPrefs = shukan.host.MemorySharedPreferences()
    val attachingList = androidx.preference.ListPreference(context).apply {
        key = "attaching-list"
        setDefaultValue("from-default")
        setSharedPreferences(attachListPrefs)
    }
    check("attachment to an empty store persists a list default", attachingList.value == "from-default" && attachListPrefs.getString("attaching-list", null) == "from-default")
    val attachMultiPrefs = shukan.host.MemorySharedPreferences()
    val attachingMulti = androidx.preference.MultiSelectListPreference(context).apply {
        key = "attaching-multi"
        setDefaultValue(setOf("from-default"))
        setSharedPreferences(attachMultiPrefs)
    }
    check("attachment to an empty store persists a multi-select default", attachingMulti.values == setOf("from-default") && attachMultiPrefs.getStringSet("attaching-multi", null) == setOf("from-default"))
    val loadedTextPrefs = shukan.host.MemorySharedPreferences().apply { edit().putString("loaded-text", "stored").apply() }
    val loadedText = androidx.preference.EditTextPreference(context).apply {
        key = "loaded-text"
        setDefaultValue("from-default")
        setSharedPreferences(loadedTextPrefs)
    }
    check("attachment loads the stored value over the default", loadedText.text == "stored")

    // Persistence guards: a non-persistent preference, or one with an empty key, never writes.
    val guardedPrefs = shukan.host.MemorySharedPreferences()
    val nonPersistent = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "non-persistent"
        setDefaultValue(true)
        setPersistent(false)
        setSharedPreferences(guardedPrefs)
    }
    nonPersistent.setChecked(false)
    check("a non-persistent preference never writes to SharedPreferences", !guardedPrefs.contains("non-persistent") && !nonPersistent.isChecked)
    val emptyKey = androidx.preference.EditTextPreference(context).apply {
        key = ""
        setDefaultValue("from-default")
        setSharedPreferences(guardedPrefs)
    }
    emptyKey.text = "typed"
    check("a preference with an empty key never writes to SharedPreferences", guardedPrefs.all.isEmpty() && emptyKey.text == "typed")

    // A screen carries its SharedPreferences to its children, recursively and including
    // preferences (and groups) added after the screen was attached.
    val screenPrefs = shukan.host.MemorySharedPreferences()
    val screenGroup = androidx.preference.PreferenceScreen(context)
    val screen = androidx.preference.PreferenceScreen(context).apply {
        val nested = androidx.preference.SwitchPreferenceCompat(context).apply {
            key = "nested"
            setDefaultValue(true)
        }
        screenGroup.addPreference(nested)
        addPreference(screenGroup)
    }
    screen.setSharedPreferences(screenPrefs)
    val nestedSwitch = screenGroup.getPreference(0) as androidx.preference.SwitchPreferenceCompat
    check("attachment propagates recursively to nested children and persists their defaults", nestedSwitch.isChecked && screenPrefs.getBoolean("nested", false))
    val lateSwitch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "late"
        setDefaultValue(true)
    }
    screen.addPreference(lateSwitch)
    check("a preference added after attachment is attached and persists its default", lateSwitch.isChecked && screenPrefs.getBoolean("late", false))
    val lateGroup = androidx.preference.PreferenceScreen(context)
    screen.addPreference(lateGroup)
    val lateNested = androidx.preference.EditTextPreference(context).apply {
        key = "late-nested"
        setDefaultValue("from-default")
    }
    lateGroup.addPreference(lateNested)
    check("a preference added to a group added after attachment is attached too", lateNested.text == "from-default" && screenPrefs.getString("late-nested", null) == "from-default")

    // Two screens attached to different source files do not interfere, even with the same key.
    val sourceOneScreen = androidx.preference.PreferenceScreen(context)
    val sourceOneSwitch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "same-key"
        setDefaultValue(false)
    }
    sourceOneScreen.addPreference(sourceOneSwitch)
    sourceOneScreen.attachSourcePreferences(context, "one")
    val sourceTwoScreen = androidx.preference.PreferenceScreen(context)
    val sourceTwoSwitch = androidx.preference.SwitchPreferenceCompat(context).apply {
        key = "same-key"
        setDefaultValue(true)
    }
    sourceTwoScreen.addPreference(sourceTwoSwitch)
    sourceTwoScreen.attachSourcePreferences(context, "two")
    sourceOneSwitch.setChecked(true)
    val sourceOnePrefs = context.getSharedPreferences("source_one", android.content.Context.MODE_PRIVATE)
    val sourceTwoPrefs = context.getSharedPreferences("source_two", android.content.Context.MODE_PRIVATE)
    check("two screens attached to different source files do not interfere", sourceOnePrefs.getBoolean("same-key", false) && sourceTwoPrefs.getBoolean("same-key", false) && sourceOneSwitch.isChecked && sourceTwoSwitch.isChecked)
    sourceTwoSwitch.setChecked(false)
    check("changing one source's value leaves the other source's file and value alone", !sourceTwoPrefs.getBoolean("same-key", true) && sourceOnePrefs.getBoolean("same-key", false) && sourceOneSwitch.isChecked && !sourceTwoSwitch.isChecked)

    // Explicitly clearing a text or list value with null is a value: the default no longer applies.
    val clearTextPrefs = shukan.host.MemorySharedPreferences()
    val clearedText = androidx.preference.EditTextPreference(context).apply {
        key = "clear-text"
        setDefaultValue("from-default")
        setSharedPreferences(clearTextPrefs)
    }
    clearedText.text = null
    check("setText(null) after a default makes getText return null", clearedText.text == null && !clearTextPrefs.contains("clear-text"))
    val clearListPrefs = shukan.host.MemorySharedPreferences()
    val clearedList = androidx.preference.ListPreference(context).apply {
        key = "clear-list"
        setDefaultValue("from-default")
        setSharedPreferences(clearListPrefs)
    }
    clearedList.setValue(null)
    check("setValue(null) after a default makes getValue return null", clearedList.value == null && !clearListPrefs.contains("clear-list"))

    // Summary providers: getSummary asks the provider, setSummary is refused while one is set.
    val providedText = androidx.preference.EditTextPreference(context).apply {
        key = "provided-text"
        setDefaultValue("from-default")
    }
    providedText.summaryProvider = androidx.preference.EditTextPreference.SimpleSummaryProvider.getInstance()
    check("EditTextPreference SimpleSummaryProvider shows the text", providedText.summary == "from-default")
    check("EditTextPreference SimpleSummaryProvider is a singleton", androidx.preference.EditTextPreference.SimpleSummaryProvider.getInstance() === androidx.preference.EditTextPreference.SimpleSummaryProvider.getInstance())
    providedText.text = null
    check("EditTextPreference SimpleSummaryProvider shows Not set when empty", providedText.summary == "Not set") { providedText.summary.toString() }
    check("setSummary while a summary provider is set throws", runCatching { providedText.summary = "nope" }.exceptionOrNull() is IllegalStateException)
    val providedList = androidx.preference.ListPreference(context).apply {
        key = "provided-list"
        setEntries(arrayOf<CharSequence>("Alpha", "Beta"))
        setEntryValues(arrayOf<CharSequence>("a", "b"))
        setValue("b")
    }
    providedList.summaryProvider = androidx.preference.ListPreference.SimpleSummaryProvider.getInstance()
    check("ListPreference SimpleSummaryProvider shows the entry", providedList.summary == "Beta") { providedList.summary.toString() }
    check("ListPreference SimpleSummaryProvider is a singleton", androidx.preference.ListPreference.SimpleSummaryProvider.getInstance() === androidx.preference.ListPreference.SimpleSummaryProvider.getInstance())
    providedList.setValue(null)
    check("ListPreference SimpleSummaryProvider shows Not set when empty", providedList.summary == "Not set") { providedList.summary.toString() }
    val customProvided = androidx.preference.EditTextPreference(context).apply {
        key = "custom-provided"
        setText("typed")
        summaryProvider = androidx.preference.Preference.SummaryProvider<androidx.preference.EditTextPreference> { "custom summary" }
    }
    check("a custom summary provider supplies the summary and is kept", customProvided.summary == "custom summary" && customProvided.summaryProvider != null)

    // ListPreference bare-% summary safety (%s substitution is covered by fixtures 43 and 47).
    val formattedList = androidx.preference.ListPreference(context).apply {
        key = "formatted-list"
        setEntries(arrayOf<CharSequence>("Alpha", "Beta"))
        setEntryValues(arrayOf<CharSequence>("a", "b"))
        setValue("b")
        summary = "100% quality"
    }
    check("ListPreference leaves a summary with a bare % intact", formattedList.summary == "100% quality") { formattedList.summary.toString() }

    // PreferenceCategory and recursive findPreference.
    val catScreen = androidx.preference.PreferenceScreen(context)
    val category = androidx.preference.PreferenceCategory(context).apply { title = "Section" }
    val nestedInCat = androidx.preference.EditTextPreference(context).apply { key = "nested_in_cat" }
    category.addPreference(nestedInCat)
    catScreen.addPreference(category)
    check("findPreference finds a preference inside a PreferenceCategory", catScreen.findPreference("nested_in_cat") === nestedInCat && catScreen.findPreference(null) == null)

    // FileSharedPreferences: all types survive a reload from disk, listeners fire, and filenames are safe.
    val persistDir = Files.createTempDirectory("shukan-persist-prefs").toFile()
    val firstApp = shukan.host.HostApplication(persistDir)
    val firstPrefs = firstApp.getSharedPreferences("source_999", android.content.Context.MODE_PRIVATE)
    val notifiedKeys = mutableListOf<String>()
    val spListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key -> notifiedKeys += key }
    firstPrefs.registerOnSharedPreferenceChangeListener(spListener)
    firstPrefs.edit()
        .putString("url", "https://server.local:8080")
        .putBoolean("hd", true)
        .putInt("port", 8080)
        .putLong("since", 1_700_000_000_000L)
        .putFloat("scale", 1.5f)
        .putStringSet("langs", mutableSetOf("en", "ja"))
        .commit()
    check("FileSharedPreferences notifies registered listeners on commit", notifiedKeys.toSet() == setOf("url", "hd", "port", "since", "scale", "langs")) { notifiedKeys.toString() }
    val secondApp = shukan.host.HostApplication(persistDir)
    val reloaded = secondApp.getSharedPreferences("source_999", android.content.Context.MODE_PRIVATE)
    check(
        "FileSharedPreferences reloads all types across HostApplication instances",
        reloaded.getString("url", null) == "https://server.local:8080" &&
            reloaded.getBoolean("hd", false) &&
            reloaded.getInt("port", 0) == 8080 &&
            reloaded.getLong("since", 0L) == 1_700_000_000_000L &&
            reloaded.getFloat("scale", 0f) == 1.5f &&
            reloaded.getStringSet("langs", null) == setOf("en", "ja"),
    ) { reloaded.all.toString() }
    reloaded.edit().remove("port").commit()
    val thirdApp = shukan.host.HostApplication(persistDir)
    check("FileSharedPreferences persists removals", !thirdApp.getSharedPreferences("source_999", android.content.Context.MODE_PRIVATE).contains("port"))
    check(
        "FileSharedPreferences.encodeFileName keeps normal names readable and escapes path separators",
        shukan.host.FileSharedPreferences.encodeFileName("source_123") == "source_123.json" &&
            !shukan.host.FileSharedPreferences.encodeFileName("../evil/name").contains("/") &&
            !shukan.host.FileSharedPreferences.encodeFileName("../evil/name").contains(".."),
    )
}

/** The settings-dialog widgets and Toast: data-only stand-ins, so these check state, not drawing. */
private fun dialogWidgetChecks() {
    val context = shukan.host.HostApplication(Files.createTempDirectory("shukan-dialog-checks").toFile())

    // EditText keeps its text and calls its watchers on setText, as Android does: the
    // watcher the settings code registers reads the new text from the Editable it is handed.
    val editText = android.widget.EditText(context)
    val events = mutableListOf<String>()
    editText.addTextChangedListener(
        object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {
                events += "before:$s:$start:$count:$after"
            }

            override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
                events += "on:$s:$start:$before:$count"
            }

            override fun afterTextChanged(s: android.text.Editable) {
                events += "after:$s"
            }
        },
    )
    editText.setText("https://example.org")
    check("EditText text round-trips through getText as an Editable", editText.getText().toString() == "https://example.org" && editText.getText().length == 19)
    check("EditText watchers are called on setText with the old and new text", events == listOf("before::0:0:19", "on:https://example.org:0:0:19", "after:https://example.org")) { events.toString() }
    editText.setText("other")
    check("EditText replaces its text", editText.getText().toString() == "other")
    editText.setHint("Address")
    editText.setInputType(17)
    editText.setHorizontallyScrolling(true)
    editText.selectAll()
    check("EditText keeps its hint, input type and scrolling flag", editText.hint?.toString() == "Address" && editText.inputType == 17 && editText.isHorizontallyScrolling) {
        "${editText.hint} ${editText.inputType} ${editText.isHorizontallyScrolling}"
    }

    // View fields, through the button a settings dialog's watcher enables and disables.
    val button = android.widget.Button(context)
    check("a Button starts enabled and visible", button.isEnabled && button.visibility == android.view.View.VISIBLE)
    button.setEnabled(false)
    button.visibility = android.view.View.GONE
    button.tag = "ok"
    button.id = 16908313
    check("View keeps enabled, visibility, tag and id", !button.isEnabled && button.visibility == android.view.View.GONE && button.tag == "ok" && button.id == 16908313)
    check("findViewById returns the view for its own id and null for another", button.findViewById(16908313) === button && button.findViewById(1) == null)
    check("getRootView returns the view itself", editText.rootView === editText)

    // post queues on the host Handler (a background thread), so the runnable runs soon after.
    val posted = java.util.concurrent.CountDownLatch(1)
    val postQueued = editText.post { posted.countDown() }
    check("View.post runs the runnable", postQueued && posted.await(5, java.util.concurrent.TimeUnit.SECONDS))

    // Toast: makeText keeps the text and duration, show only logs it (no screen in the host).
    check("Toast LENGTH constants are Android's", android.widget.Toast.LENGTH_SHORT == 0 && android.widget.Toast.LENGTH_LONG == 1)
    check(
        "Toast.makeText(...).show() does not throw",
        runCatching { android.widget.Toast.makeText(context, "saved", android.widget.Toast.LENGTH_SHORT).show() }.isSuccess,
    )
    check(
        "Toast.makeText with a resource id does not throw and keeps the duration",
        run {
            val toast = android.widget.Toast.makeText(context, 42, android.widget.Toast.LENGTH_LONG)
            toast.duration == android.widget.Toast.LENGTH_LONG && runCatching { toast.show() }.isSuccess
        },
    )
}

/** The Android stand-ins, checked against what Android's own classes return (values known from Android). */
private fun shimChecks() {
    println("Android stand-ins")
    check("Base64 DEFAULT ends with a newline, like Android", android.util.Base64.encodeToString("hello".toByteArray(), android.util.Base64.DEFAULT) == "aGVsbG8=\n")
    check("Base64 NO_WRAP | NO_PADDING", android.util.Base64.encodeToString("hello".toByteArray(), android.util.Base64.NO_WRAP or android.util.Base64.NO_PADDING) == "aGVsbG8")
    check("Base64 URL_SAFE uses - and _", android.util.Base64.encodeToString(byteArrayOf(-5, -1, -2), android.util.Base64.URL_SAFE or android.util.Base64.NO_WRAP) == "-__-")
    check("Base64 wraps at 76 characters", android.util.Base64.encodeToString(ByteArray(100), android.util.Base64.DEFAULT).lines().first().length == 76)
    check("Base64 decodes with newlines and without padding", String(android.util.Base64.decode("aGVs\nbG8", android.util.Base64.DEFAULT)) == "hello")
    check("Base64 decodes URL_SAFE", android.util.Base64.decode("-__-", android.util.Base64.URL_SAFE).toList() == listOf<Byte>(-5, -1, -2))
    fun decoded(text: String, flags: Int = android.util.Base64.DEFAULT) =
        runCatching { String(android.util.Base64.decode(text, flags), Charsets.ISO_8859_1) }.getOrElse { "${it.message}" }
    check("Base64 skips characters outside its alphabet, like Android", decoded("\"aG-V.s\u000bbG8=\";") == "hello" && decoded("!!!") == "") {
        "${decoded("\"aG-V.s\u000bbG8=\";")}, ${decoded("!!!")}"
    }
    check("Base64 skips the other alphabet's characters", decoded("aG+Vs/bG8", android.util.Base64.URL_SAFE) == "hello")
    for (bad in listOf("a", "aGVsb", "=", "a=", "aG=", "aG=x", "aGVsbG8==", "aGVsbG8=aGVs")) {
        check("Base64 refuses \"$bad\"", decoded(bad) == "bad base-64") { decoded(bad) }
    }
    check("Base64 decodes a part of an array", String(android.util.Base64.decode("xxaGVsbG8=xx".toByteArray(), 2, 8, android.util.Base64.DEFAULT)) == "hello")
    check("Base64 decodes every length", (0..66).all { n ->
        val bytes = ByteArray(n) { (it * 37 + n).toByte() }
        listOf(0, 1, 2, 3, 4, 8, 9, 10).all { flags -> android.util.Base64.decode(android.util.Base64.encode(bytes, flags), flags).contentEquals(bytes) }
    })
    check("SystemClock counts from long before the host started, as from a phone's start", android.os.SystemClock.elapsedRealtime() > 3_600_000 &&
        android.os.SystemClock.uptimeMillis() > 3_600_000 && android.os.SystemClock.elapsedRealtimeNanos() > 3_600_000_000_000) {
        "${android.os.SystemClock.elapsedRealtime()}"
    }
    check("Build.VERSION.SDK_INT is the Android 10 the User-Agent claims", android.os.Build.VERSION.SDK_INT == 29)
    val context = ContextWrapper()
    val wrapper = ContextWrapper(context)
    check("ContextWrapper exposes the base resources and a normal light configuration", run {
        val resources = wrapper.resources
        resources === context.resources && resources.configuration.uiMode == 0x11
    })
    val sentence = android.icu.text.BreakIterator.getWordInstance().apply { setText("one two") }
    check("icu BreakIterator finds word boundaries", generateSequence(sentence.first()) { sentence.next().takeIf { it != android.icu.text.BreakIterator.DONE } }.toList() == listOf(0, 3, 4, 7))
    check("AppInfo is called on its instance, as extensions do", eu.kanade.tachiyomi.AppInfo::class.java.getMethod("getVersionName").modifiers.let { !java.lang.reflect.Modifier.isStatic(it) })
    check("icu Normalizer2 NFKC folds a full-width letter", android.icu.text.Normalizer2.getNFKCInstance().normalize("\uFF21") == "A")
    check("ProtoBuf is available through Injekt, as in Mihon", runCatching { uy.kohesive.injekt.Injekt.get<kotlinx.serialization.protobuf.ProtoBuf>() }.isSuccess)
    // The codec extensions call statically to cache fetched data in a private file: bytes must
    // survive a compress/decompress round-trip through a file, called the way the compiled
    // extension code calls it (buffered sink/source around the static methods).
    val zstdPayload = "{\"filters\":[\"café\"]}".toByteArray(Charsets.UTF_8)
    val zstdFile = Files.createTempFile("shukan-zstd-cache", ".zst").toFile()
    val zstdRoundTrip =
        try {
            com.squareup.zstd.okio.OkioZstd.zstdCompress(zstdFile.sink()).buffer().use { it.write(zstdPayload) }
            val stored = zstdFile.readBytes()
            val readBack = com.squareup.zstd.okio.OkioZstd.zstdDecompress(zstdFile.source()).buffer().use { it.readByteArray() }
            stored.contentEquals(zstdPayload) && readBack.contentEquals(zstdPayload)
        } finally {
            zstdFile.delete()
        }
    check("OkioZstd round-trips cache bytes unchanged through a file, as extensions call it", zstdRoundTrip)
    check(
        "OkioZstd compress and decompress are static, as the extensions call them",
        run {
            val type = com.squareup.zstd.okio.OkioZstd::class.java
            java.lang.reflect.Modifier.isStatic(type.getMethod("zstdCompress", okio.Sink::class.java).modifiers) &&
                java.lang.reflect.Modifier.isStatic(type.getMethod("zstdDecompress", okio.Source::class.java).modifiers)
        },
    )
    check("http.agent is defined, as on Android, and looks like Android's", System.getProperty("http.agent")?.startsWith("Dalvik/") == true) { System.getProperty("http.agent").toString() }
    check("http.agent is not overwritten when already set", run {
        val before = System.getProperty("http.agent")
        System.setProperty("http.agent", "custom/1")
        shukan.host.AndroidSystemProperties.install()
        val kept = System.getProperty("http.agent") == "custom/1"
        System.setProperty("http.agent", before)
        kept
    })
    icuChecks()
    preferenceChecks()
    dialogWidgetChecks()
    // Cookies set through CookieManager are the ones requests send, and the reverse.
    val helper = eu.kanade.tachiyomi.network.NetworkHelper()
    val manager = android.webkit.CookieManager.getInstance()
    manager.removeAllCookies(null)
    manager.setCookie("https://example.org/a", "token=abc; Path=/")
    check("CookieManager sets a cookie the jar sends", helper.cookieJar.loadForRequest("https://example.org/b".toHttpUrl()).any { it.name == "token" && it.value == "abc" })
    check("CookieManager.getCookie returns the Cookie header value", manager.getCookie("https://example.org/b") == "token=abc")
    check("CookieManager.removeAllCookies empties the jar", run { manager.removeAllCookies(null); manager.getCookie("https://example.org/b") == null && !manager.hasCookies() })
}
