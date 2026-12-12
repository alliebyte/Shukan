// SPDX-License-Identifier: MPL-2.0
package shukan.host.transport

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import shukan.host.Bridge
import shukan.host.network.HttpTransport
import shukan.host.natives.Natives
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.time.measureTime

/**
 * Debug A/B entry point for --sweep and --runner. It lives in test classes and can be packaged
 * separately for a signed Debug probe. Only site-neutral metrics are printed.
 */
object TransportImageProbe {
    @JvmStatic
    fun runFromFile(argument: String): String {
        val file = if (argument.startsWith("resource:")) {
            ClassLoader.getSystemResourceAsStream(argument.removePrefix("resource:"))
                ?.bufferedReader()?.use { it.readText() } ?: error("Probe configuration resource is missing")
        } else {
            File(argument).readText()
        }
        val config = Json.parseToJsonElement(file).jsonObject
        config["fixtureBaseUrl"]?.jsonPrimitive?.content?.let {
            require(it.startsWith("http://127.0.0.1:"))
            System.setProperty("shukan.contract.baseUrl", it)
        }
        val scratch = Files.createTempDirectory("shukan-image-probe").toFile()
        val routes = ConcurrentHashMap<String, String>()
        HttpTransport.imageRouteObserver = { file, route -> routes[file] = route }
        try {
            return Probe(config, scratch, routes).run()
        } finally {
            HttpTransport.imageRouteObserver = null
            scratch.deleteRecursively()
        }
    }

    private class Probe(
        private val config: JsonObject,
        private val scratch: File,
        private val routes: Map<String, String>,
    ) {
        private val calls = AtomicInteger()
        private fun option(name: String) = config.getValue(name).jsonPrimitive.content
        private fun JsonObject.text(key: String) = getValue(key).jsonPrimitive.content

        private fun call(method: String, args: JsonObject): JsonObject {
            val request = buildJsonObject {
                put("id", "transport-probe-${calls.incrementAndGet()}")
                put("method", method)
                put("args", args)
            }
            val result = Json.parseToJsonElement(Bridge.call(request.toString())).jsonObject
            if ("error" in result) {
                val error = result.getValue("error").jsonObject
                val code = error.text("code")
                val extra = listOfNotNull(error["kind"], error["status"]).joinToString("/")
                throw IllegalStateException("$method $code/$extra")
            }
            return result.getValue("ok").jsonObject
        }

        fun run(): String {
            val initialNative = HttpTransport.urlSessionExchanges.get()
            val initialFallbacks = HttpTransport.javaFallbacks.get()
            call("host.init", buildJsonObject {
                put("contractVersion", 1)
                put("dataDirectory", scratch.resolve("host").path)
            })
            val jar = config["fixtureJar"]?.jsonPrimitive?.content?.let(::File) ?: installedJar()
            val loaded = call("extension.load", buildJsonObject { put("jar", jar.path) })
            val source = loaded.getValue("sources").jsonArray.map { it.jsonObject }
                .single { it.text("name").equals(option("source"), ignoreCase = true) }
            val sourceId = source.text("id")
            val useFixture = "fixtureJar" in config
            val series = option("series")
            val manga = call(if (useFixture) "source.popular" else "source.search", buildJsonObject {
                put("sourceId", sourceId)
                put("page", 1)
                if (!useFixture) put("query", series)
            }).getValue("mangas").jsonArray.map { it.jsonObject }
                .single { it.text("title").equals(series, ignoreCase = true) }
            val chapter = call("source.mangaUpdate", buildJsonObject {
                put("sourceId", sourceId)
                put("manga", manga)
                put("fetchDetails", false)
            }).getValue("chapters").jsonArray.map { it.jsonObject }
                .single { it.text("name").equals(option("chapter"), ignoreCase = true) }
            val pages = call("source.pages", buildJsonObject {
                put("sourceId", sourceId)
                put("chapter", chapter)
            }).getValue("pages").jsonArray.map { it.jsonObject }.associateBy { it.getValue("index").jsonPrimitive.int + 1 }
            val single = listOf(option("singlePage").toInt())
            val multiple = config.getValue("concurrentPages").jsonArray.map { it.jsonPrimitive.int }
            require(single.single() in pages && multiple.size in 2..4 && multiple.distinct() == multiple && multiple.all { it in pages })
            println("image probe: ${if (HttpTransport.urlSessionEnabled()) "urlsession" else "java"}; chapter pages=${pages.size}")
            println("image probe: setup native=${HttpTransport.urlSessionExchanges.get() - initialNative} " +
                "fallbacks=${HttpTransport.javaFallbacks.get() - initialFallbacks}")
            val one = phase("one", sourceId, pages, single)
            val concurrent = phase("concurrent", sourceId, pages, multiple)
            val total = 1 + multiple.size
            val message = "image probe: ${one + concurrent}/$total images succeeded"
            println(message)
            check(one + concurrent == total) { message }
            return message
        }

        private fun installedJar(): File {
            val folder = File(System.getProperty("user.home"), "Library/Application Support/Extensions")
            val installed = Json.parseToJsonElement(folder.resolve("installed.json").readText()).jsonObject
            val entry = installed.getValue("extensions").jsonArray.map { it.jsonObject }
                .single { it.text("name").equals(option("extension"), ignoreCase = true) }
            val file = entry.text("jarFile")
            require(File(file).name == file)
            return folder.resolve("jars").resolve(file)
        }

        private fun phase(label: String, sourceId: String, pages: Map<Int, JsonObject>, indices: List<Int>): Int {
            val workers = Executors.newFixedThreadPool(indices.size)
            val sampler = Executors.newSingleThreadScheduledExecutor()
            val ready = CountDownLatch(indices.size)
            val start = CountDownLatch(1)
            try {
                val results = indices.map { index ->
                    workers.submit<Image> {
                        ready.countDown()
                        start.await()
                        val output = scratch.resolve("$label-$index.img")
                        try {
                            val elapsed = measureTime {
                                call("source.pageImage", buildJsonObject {
                                    put("sourceId", sourceId)
                                    put("page", pages.getValue(index))
                                    put("destination", output.path)
                                })
                            }
                            Image(index, routes[output.name] ?: "unknown", elapsed.inWholeMilliseconds, output)
                        } catch (failure: IllegalStateException) {
                            Image(index, routes[output.name] ?: "unknown", error = failure.message ?: "bridge failure")
                        }
                    }
                }
                ready.await()
                val nativeBefore = HttpTransport.urlSessionExchanges.get()
                val fallbackBefore = HttpTransport.javaFallbacks.get()
                val initialFootprint = Natives.httpProcessFootprint()
                val peak = AtomicLong(initialFootprint)
                val samples = sampler.scheduleAtFixedRate({
                    peak.accumulateAndGet(Natives.httpProcessFootprint(), ::maxOf)
                }, 20, 20, TimeUnit.MILLISECONDS)
                val began = System.nanoTime()
                println("image probe: $label start")
                start.countDown()
                val images = results.map { it.get() }
                val elapsed = (System.nanoTime() - began) / 1_000_000
                samples.cancel(false)
                sampler.shutdown()
                sampler.awaitTermination(1, TimeUnit.SECONDS)
                val finalFootprint = Natives.httpProcessFootprint()
                val highWater = maxOf(finalFootprint, peak.get())
                println("image probe: $label end ${elapsed}ms native=${HttpTransport.urlSessionExchanges.get() - nativeBefore} " +
                    "fallbacks=${HttpTransport.javaFallbacks.get() - fallbackBefore} " +
                    "footprintBytes=$initialFootprint/$highWater/$finalFootprint")
                for (image in images) {
                    println("image probe: $label page ${image.index}: route=${image.route} ${image.summary()}")
                }
                return images.count { it.error == null }
            } finally {
                sampler.shutdownNow()
                workers.shutdownNow()
            }
        }
    }

    private data class Image(
        val index: Int,
        val route: String,
        val millis: Long = 0,
        val file: File? = null,
        val error: String? = null,
    ) {
        fun summary(): String {
            if (file == null) return error ?: "missing output"
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val chunk = ByteArray(8192)
                while (true) {
                    val read = input.read(chunk)
                    if (read < 0) break
                    digest.update(chunk, 0, read)
                }
            }
            val hash = digest.digest().joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }
            return "${millis}ms ${file.length()} bytes sha256=$hash"
        }
    }
}
