// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.awaitSuccess
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlin.coroutines.coroutineContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import shukan.host.network.HttpTransport
import shukan.host.ExtensionApk
import shukan.host.ExtensionLoader
import shukan.host.HostCookies
import shukan.host.HostEnvironment
import shukan.host.web.Clearances
import shukan.host.web.WebCookies
import java.io.File
import java.io.IOException
import java.lang.reflect.InvocationTargetException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.ConcurrentHashMap
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get

const val CONTRACT_VERSION = 1
const val HOST_VERSION = "0.1.3"

/** How much of a page image goes to its file at a time. */
private const val WRITE_BYTES = 64 * 1024

/** The largest image saved. A page is a few megabytes; this stops an endless answer from filling the storage. */
private const val MAX_IMAGE_BYTES = 128L * 1024 * 1024

private const val MAX_EARLY_CANCELS = 256

/** Everything the host keeps between calls: the loaded extensions and the calls in flight. */
internal object HostState {
    @Volatile
    var initialized = false

    private class LoadedEntry(
        val loaded: shukan.host.LoadedExtension,
        val jarKey: String,
        val jarPath: String,
        val sources: List<CatalogueSource>,
    )

    private val extensions = HashMap<String, LoadedEntry>()
    private val sources = ConcurrentHashMap<Long, CatalogueSource>()

    /**
     * Canonical jar paths the app has retired (an update's old jar, a removed extension's jar).
     * Fenced under the same lock as load and unload, and kept even when nothing is loaded, so a
     * load that was handed over before the retirement is rejected before any constructor runs
     * instead of resurrecting sources the installer has already removed.
     */
    private val retiredJars = HashSet<String>()

    /** Calls in flight by request `id`, so `host.cancel` can find them. */
    val calls = ConcurrentHashMap<String, CallState>()

    /**
     * Calls cancelled before they arrived: `host.cancel` has a worker of its own, so it can overtake
     * a call that still waits for a free one. The newest [MAX_EARLY_CANCELS]; most name calls that
     * had just finished.
     */
    private val earlyCancels = LinkedHashSet<String>()

    fun cancel(target: String): Boolean {
        calls[target]?.let { it.cancel(); return true }
        synchronized(earlyCancels) {
            earlyCancels.add(target)
            if (earlyCancels.size > MAX_EARLY_CANCELS) earlyCancels.remove(earlyCancels.first())
        }
        // It may have arrived in between and looked before the line above.
        val state = calls[target] ?: return false
        synchronized(earlyCancels) { earlyCancels.remove(target) }
        state.cancel()
        return true
    }

    /** Whether the call [id], now registered in [calls], was cancelled before; answers so once. */
    fun wasCancelledEarly(id: String): Boolean = synchronized(earlyCancels) { earlyCancels.remove(id) }

    private fun keyOf(jar: File) = "${jar.canonicalPath}|${jar.length()}|${jar.lastModified()}"

    /** Loading and unloading are rare, so they take one lock rather than one per extension. */
    @Synchronized
    fun load(jar: File, expectedSha256: String? = null): JsonObject {
        if (!jar.isFile) throw BridgeException("extensionInvalid", "There is no extension file at ${jar.path}.")
        if (jar.canonicalPath in retiredJars) {
            throw BridgeException("extensionInvalid", "This extension file was retired by an update or removal and is no longer loaded.")
        }
        val info =
            try {
                check(expectedSha256 == null || ExtensionApk.sha256(jar) == expectedSha256) {
                    "The converted extension jar has changed since installation."
                }
                ExtensionLoader.readInfo(jar)
            } catch (e: IllegalStateException) {
                throw BridgeException("extensionInvalid", e.message ?: "The extension file cannot be read.", cause = e)
            } catch (e: IOException) {
                throw BridgeException("extensionInvalid", "The extension file cannot be read: ${e.message}", cause = e)
            }
        val key = keyOf(jar)
        val existing = extensions[info.packageName]
        if (existing != null && existing.jarKey == key) {
            existing.sources.forEach { sources[it.id] = it }
            return describe(existing)
        }
        if (existing != null) unloadLocked(info.packageName)

        val loaded =
            try {
                ExtensionLoader.load(jar, info)
            } catch (e: InvocationTargetException) {
                // The extension's constructor threw.
                throw ExtensionFailure(e.targetException ?: e)
            } catch (e: ExceptionInInitializerError) {
                throw ExtensionFailure(e.cause ?: e)
            } catch (e: LinkageError) {
                // NoClassDefFoundError, VerifyError, UnsupportedClassVersionError: it needs classes this host lacks.
                throw BridgeException("extensionInvalid", "The extension cannot be loaded by this host: $e", cause = e)
            } catch (e: ClassNotFoundException) {
                throw BridgeException("extensionInvalid", "The extension's entry class is missing: ${e.message}", cause = e)
            } catch (e: IllegalStateException) {
                throw BridgeException("extensionInvalid", e.message ?: "The extension is not valid.", cause = e)
            }
        val catalogue = loaded.sources.filterIsInstance<CatalogueSource>()
        val entry = LoadedEntry(loaded, key, jar.canonicalPath, catalogue)
        extensions[info.packageName] = entry
        catalogue.forEach { sources[it.id] = it }
        return describe(entry)
    }

    private fun describe(entry: LoadedEntry): JsonObject =
        buildJsonObject {
            put("extension", entry.loaded.info.toJson())
            put("sources", JsonArray(entry.sources.map { it.toSourceInfoJson() }))
            put("skippedSources", entry.loaded.sources.size - entry.sources.size)
        }

    /**
     * Unloads the extension. Without `retiredJar` this is the plain unload of earlier callers, and
     * any jar may be loaded again.
     *
     * With `retiredJar`, that jar's canonical path is retired under the same lock as [load], even
     * when nothing is loaded, so a load of it that arrives afterwards (one handed over before the
     * app removed or replaced the extension) is refused before any constructor runs. The extension
     * is then unloaded only if it is loaded **from that jar**: a different jar (an update that was
     * already loaded) stays loaded and the answer is `false`.
     */
    @Synchronized
    fun unload(packageName: String, retiredJar: String? = null): Boolean {
        if (retiredJar == null) return unloadLocked(packageName)
        val path = File(retiredJar).canonicalPath
        retiredJars.add(path)
        if (extensions[packageName]?.jarPath != path) return false
        return unloadLocked(packageName)
    }

    private fun unloadLocked(packageName: String): Boolean {
        val entry = extensions.remove(packageName) ?: return false
        for (source in entry.sources) {
            // Another extension may carry the same source; what it loaded stays, or takes over.
            if (!sources.remove(source.id, source)) continue
            extensions.values.firstNotNullOfOrNull { other -> other.sources.lastOrNull { it.id == source.id } }
                ?.let { sources[source.id] = it }
        }
        // The class loader is not closed: a call that is still running may need another of the
        // extension's classes. The collector closes the jar once nothing uses the extension.
        return true
    }

    fun source(id: Long): CatalogueSource =
        sources[id] ?: throw BridgeException(
            "sourceNotFound",
            "No source with id $id is loaded. Call extension.load first.",
            buildJsonObject { put("sourceId", id.toString()) },
        )
}

/** The methods of docs/bridge-contract.md section 5. */
internal object Dispatcher {
    suspend fun dispatch(
        method: String,
        args: JsonObject,
    ): JsonElement {
        if (method != "host.init" && method != "host.cancel" && !HostState.initialized) {
            throw BridgeException("notInitialized", "host.init must be called before \"$method\".")
        }
        return when (method) {
            "host.init" -> init(args)
            "host.cancel" -> cancel(args)
            "extension.inspect" -> inspect(args)
            "extension.convertApk" -> convertApk(args)
            "extension.load" -> HostState.load(File(args.requireString("jar")), args.optString("sha256"))
            "extension.unload" -> buildJsonObject { put("unloaded", HostState.unload(args.requireString("packageName"), args.optString("retiredJar"))) }
            "source.filters" -> filters(args)
            "source.popular" -> popular(args)
            "source.latest" -> latest(args)
            "source.search" -> search(args)
            "source.mangaUpdate" -> mangaUpdate(args)
            "source.pages" -> pages(args)
            "source.pageImage" -> pageImage(args)
            "source.fetchUrl" -> fetchUrl(args)
            "source.mangaUrl" -> mangaUrl(args)
            "source.chapterUrl" -> chapterUrl(args)
            "source.preferences" -> preferences(args)
            "source.setPreference" -> setPreference(args)
            "cookies.get" -> cookiesGet(args)
            "cookies.set" -> cookiesSet(args)
            "cookies.clear" -> cookiesClear()
            else -> throw BridgeException("unknownMethod", "There is no method \"$method\" in contract version $CONTRACT_VERSION.")
        }
    }

    private fun init(args: JsonObject): JsonElement {
        val dataDirectory = File(args.requireString("dataDirectory"))
        val appVersion = args.requireInt("contractVersion")
        if (appVersion != CONTRACT_VERSION) {
            throw BridgeException(
                "contractMismatch",
                "The app speaks contract version $appVersion but the host speaks $CONTRACT_VERSION.",
                buildJsonObject {
                    put("app", appVersion)
                    put("host", CONTRACT_VERSION)
                },
            )
        }
        HostEnvironment.start(dataDirectory)
        args.optString("persistentDirectory")?.let { HostCookies.configure(File(it)) }
        HostState.initialized = true
        // The first request needs the network client, and building it (the trusted certificates, TLS) takes
        // a third of the time of a first list page. Do it while the app loads the extension.
        HostThreads.scope.launch { runCatching { Injekt.get<NetworkHelper>().client } }
        return buildJsonObject {
            put("contractVersion", CONTRACT_VERSION)
            put("hostVersion", HOST_VERSION)
            put("java", System.getProperty("java.version") ?: "unknown")
        }
    }

    private fun cookiesGet(args: JsonObject): JsonElement {
        val url = args.requireString("url")
        if (url.toHttpUrlOrNull() == null) throw BridgeException.invalid("url", "must be an http or https address")
        return buildJsonObject { put("cookies", WebCookies.toJson(HostCookies.cookiesFor(url))) }
    }

    private fun cookiesSet(args: JsonObject): JsonElement {
        val list = args.optArray("cookies") ?: throw BridgeException.invalid("cookies", "is required")
        val cookies = WebCookies.fromJson(list)
        HostCookies.jar.addAll(cookies)
        args.optString("userAgent")?.takeIf { it.isNotBlank() }?.let { userAgent ->
            cookies.filter { it.name == "cf_clearance" }.forEach { Clearances.record(it.domain, userAgent) }
        }
        // A login from the app's website view is on disk before the call returns.
        HostCookies.flush()
        return buildJsonObject { put("stored", cookies.size) }
    }

    private fun cookiesClear(): JsonElement {
        HostCookies.clear()
        return buildJsonObject { put("cleared", true) }
    }

    private fun cancel(args: JsonObject): JsonElement {
        val cancelled = HostState.cancel(args.requireString("target"))
        return buildJsonObject { put("cancelled", cancelled) }
    }

    private fun inspect(args: JsonObject): JsonElement {
        val jar = File(args.requireString("jar"))
        if (!jar.isFile) throw BridgeException("extensionInvalid", "There is no extension file at ${jar.path}.")
        return try {
            ExtensionLoader.readInfo(jar).toJson()
        } catch (e: IllegalStateException) {
            throw BridgeException("extensionInvalid", e.message ?: "The extension file cannot be read.", cause = e)
        } catch (e: IOException) {
            throw BridgeException("extensionInvalid", "The extension file cannot be read: ${e.message}", cause = e)
        }
    }

    private fun convertApk(args: JsonObject): JsonElement {
        val apk = File(args.requireString("apk"))
        val jar = File(args.requireString("jar"))
        val cache = File(args.requireString("cache"))
        val key = args.requireString("signingKey")
        val packageName = args.requireString("packageName")
        val versionCode = args.requireInt("versionCode")
        return try {
            ExtensionApk.prepare(apk, jar, cache, key, packageName, versionCode).toJson()
        } catch (e: Exception) {
            throw BridgeException("extensionInvalid", e.message ?: "The extension APK could not be converted.", cause = e)
        }
    }

    private fun sourceOf(args: JsonObject): CatalogueSource {
        val text = args.requireString("sourceId")
        val id = text.toLongOrNull() ?: throw BridgeException.invalid("sourceId", "must hold a decimal number")
        return HostState.source(id)
    }

    private fun httpSourceOf(args: JsonObject): HttpSource =
        sourceOf(args) as? HttpSource
            ?: throw BridgeException("unsupported", "This source is not an HTTP source.")

    private fun pageNumber(args: JsonObject): Int {
        val page = args.requireInt("page")
        if (page < 1) throw BridgeException.invalid("page", "starts at 1")
        return page
    }

    private fun filters(args: JsonObject): JsonElement {
        val source = sourceOf(args)
        val list = inExtension { source.getFilterList() }
        return buildJsonObject { put("filters", JsonArray(inExtension { list.map { it.toJson() } })) }
    }

    private suspend fun popular(args: JsonObject): JsonElement {
        val source = sourceOf(args)
        val page = pageNumber(args)
        return inExtension { source.getPopularManga(page) }.toJson()
    }

    private suspend fun latest(args: JsonObject): JsonElement {
        val source = sourceOf(args)
        val page = pageNumber(args)
        if (!source.supportsLatest) throw BridgeException("unsupported", "\"${source.name}\" has no latest-updates list.")
        return inExtension { source.getLatestUpdates(page) }.toJson()
    }

    private suspend fun search(args: JsonObject): JsonElement {
        val source = sourceOf(args)
        val page = pageNumber(args)
        val query = args.optString("query") ?: ""
        val list = inExtension { source.getFilterList() }
        args.optArray("filters")?.let { applyFilterStates(list, it) }
        return inExtension { source.getSearchManga(page, query, list) }.toJson()
    }

    @Suppress("DEPRECATION")
    private suspend fun mangaUpdate(args: JsonObject): JsonElement {
        val source = sourceOf(args)
        val manga = mangaFromJson(args.requireObject("manga"), "manga")
        val chapters =
            (args.optArray("chapters") ?: JsonArray(emptyList())).mapIndexed { index, element ->
                chapterFromJson(element as? JsonObject ?: throw BridgeException.invalid("chapters[$index]", "must be an object"), "chapters[$index]")
            }
        val fetchDetails = args.optBoolean("fetchDetails", true)
        val fetchChapters = args.optBoolean("fetchChapters", true)

        val update = inExtension { source.getMangaUpdate(manga, chapters, fetchDetails, fetchChapters) }
        val details: SManga = update.manga
        // Extensions often leave these blank on the details object; the series is the one that was asked about.
        if (details.urlOrNull().isNullOrEmpty()) details.url = manga.url
        if (details.titleOrNull().isNullOrEmpty()) details.title = manga.title
        if (details.thumbnail_url.isNullOrEmpty()) details.thumbnail_url = manga.thumbnail_url
        if (fetchChapters && source is HttpSource) {
            inExtension { update.chapters.forEach { source.prepareNewChapter(it, details) } }
        }
        return buildJsonObject {
            put("manga", details.toJson())
            put("chapters", JsonArray(update.chapters.map { it.toJson() }))
        }
    }

    private suspend fun pages(args: JsonObject): JsonElement {
        val source = sourceOf(args)
        val chapter = chapterFromJson(args.requireObject("chapter"), "chapter")
        val pages = inExtension { source.getPageList(chapter) }
        return buildJsonObject { put("pages", JsonArray(pages.map { it.toJson() })) }
    }

    private suspend fun pageImage(args: JsonObject): JsonElement {
        val source = httpSourceOf(args)
        val page = pageFromJson(args.requireObject("page"), "page")
        val destination = File(args.requireString("destination"))
        if (page.imageUrl.isNullOrEmpty()) {
            page.imageUrl = inExtension { source.getImageUrl(page) }
        }
        val response = inExtension { source.getImage(page) }
        return saveBody(response, destination, page.imageUrl)
    }

    private suspend fun fetchUrl(args: JsonObject): JsonElement {
        val source = httpSourceOf(args)
        val url = args.requireString("url")
        val parsed = url.toHttpUrlOrNull()
        if (parsed == null || (parsed.scheme != "http" && parsed.scheme != "https")) {
            throw BridgeException.invalid("url", "must be an http or https address")
        }
        val destination = File(args.requireString("destination"))
        val response = inExtension { source.client.newCall(GET(url, source.headers)).awaitSuccess() }
        return saveBody(response, destination, url)
    }

    /**
     * Writes the body to a temporary file next to it, then renames it, so a half-written file is never taken for an image.
     * A body over [MAX_IMAGE_BYTES] ends the request.
     */
    private suspend fun saveBody(
        response: okhttp3.Response,
        destination: File,
        imageUrl: String?,
    ): JsonElement {
        val temporary = reserveTemporary(destination)
        destination.parentFile?.mkdirs()
        val contentType = response.header("Content-Type")
        try {
            response.use { r ->
                HttpTransport.observeImageRoute(destination.name, r)
                if (r.body.contentLength() > MAX_IMAGE_BYTES) throw imageTooLarge()
                temporary.outputStream().use { out ->
                    val input = r.body.byteStream()
                    val buffer = ByteArray(WRITE_BYTES)
                    var written = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        written += count
                        if (written > MAX_IMAGE_BYTES) throw imageTooLarge()
                        out.write(buffer, 0, count)
                    }
                }
            }
            if (temporary.length() == 0L) {
                throw BridgeException("network", "The site sent an empty file.", buildJsonObject { put("kind", "other") })
            }
            // A call cancelled while its body was arriving must not leave a finished file behind.
            coroutineContext.ensureActive()
            Files.move(temporary.toPath(), destination.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (e: Throwable) {
            temporary.delete()
            throw e
        } finally {
            temporaries.remove(temporary.path)
        }
        return buildJsonObject {
            put("path", destination.path)
            put("bytes", destination.length())
            if (contentType != null) put("contentType", contentType)
            if (imageUrl != null) put("imageUrl", imageUrl)
        }
    }

    /** Temporary files being written. */
    private val temporaries = ConcurrentHashMap.newKeySet<String>()

    /**
     * `destination.tmp`, or `destination.1.tmp` and so on while a cancelled call for the same
     * destination has not let go of the first. Few names, so what a killed app leaves is overwritten.
     */
    private fun reserveTemporary(destination: File): File =
        generateSequence(0) { it + 1 }
            .map { if (it == 0) "${destination.path}.tmp" else "${destination.path}.$it.tmp" }
            .first { temporaries.add(it) }.let(::File)

    private fun imageTooLarge() =
        BridgeException("network", "The site sent a file too large for an image.", buildJsonObject { put("kind", "other") })

    private fun mangaUrl(args: JsonObject): JsonElement {
        val source = httpSourceOf(args)
        val manga = mangaFromJson(args.requireObject("manga"), "manga")
        return buildJsonObject { put("url", inExtension { source.getMangaUrl(manga) }) }
    }

    private fun chapterUrl(args: JsonObject): JsonElement {
        val source = httpSourceOf(args)
        val chapter = chapterFromJson(args.requireObject("chapter"), "chapter")
        return buildJsonObject { put("url", inExtension { source.getChapterUrl(chapter) }) }
    }

    private fun configurableSourceOf(args: JsonObject): ConfigurableSource =
        sourceOf(args) as? ConfigurableSource
            ?: throw BridgeException("unsupported", "This source has no settings.")

    private fun preferences(args: JsonObject): JsonElement {
        val source = configurableSourceOf(args)
        val screen = buildPreferenceScreen(source)
        return buildJsonObject { put("preferences", screen.toPreferencesJson()) }
    }

    private fun setPreference(args: JsonObject): JsonElement {
        val source = configurableSourceOf(args)
        val key = args.requireString("key")
        if (key.isEmpty()) throw BridgeException.invalid("key", "must not be empty")
        val screen = buildPreferenceScreen(source)
        val preference = screen.findPreference(key)
            ?: throw BridgeException.invalid("key", "is not a preference of \"${source.name}\"")
        val accepted = applyPreferenceValue(preference, args["value"])
        return buildJsonObject {
            put("accepted", accepted)
            put("preferences", screen.toPreferencesJson())
        }
    }
}
