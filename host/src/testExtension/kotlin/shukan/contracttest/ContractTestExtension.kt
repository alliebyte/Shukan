// SPDX-License-Identifier: MPL-2.0
package shukan.contracttest

import androidx.preference.CheckBoxPreference
import androidx.preference.EditTextPreference
import androidx.preference.ListPreference
import androidx.preference.MultiSelectListPreference
import androidx.preference.Preference
import androidx.preference.PreferenceCategory
import androidx.preference.PreferenceScreen
import androidx.preference.SwitchPreferenceCompat
import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.model.Filter
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Headers
import okhttp3.Request
import okhttp3.Response

/*
 * A small Mihon extension for the bridge contract tests. It talks to a server that the test
 * runner starts on this machine (address in the system property below), so the tests never
 * touch an outside site. It is built into its own jar, separate from the host, so loading it
 * exercises the real path through the manifest and a class loader.
 *
 * What the pieces are for:
 *  - a token in each series' and chapter's `memo` that the server demands on the next request,
 *    so a bridge that drops `memo` fails;
 *  - a series whose details leave `url` and `title` unset, as real extensions do;
 *  - one page without an image address, so the host must make the second request;
 *  - an image server that wants a Referer, so images must go through the source's headers;
 *  - series ids that make the server answer with an error, a Cloudflare page, nonsense, a delay,
 *    or nothing at all.
 */

const val BASE_URL_PROPERTY = "shukan.contract.baseUrl"

class ContractTestFactory : SourceFactory {
    override fun createSources(): List<Source> = listOf(ContractSource(), ContractJapaneseSource(), NotBrowsableSource())
}

open class ContractSource(
    override val name: String = "Contract Test",
    override val lang: String = "en",
    override val supportsLatest: Boolean = true,
) : HttpSource() {
    override val baseUrl: String get() = System.getProperty(BASE_URL_PROPERTY) ?: error("$BASE_URL_PROPERTY is not set")

    private val json = Json { ignoreUnknownKeys = true }

    override fun headersBuilder(): Headers.Builder = super.headersBuilder().add("Referer", "$baseUrl/")

    // ---- lists ----

    override fun popularMangaRequest(page: Int): Request = GET("$baseUrl/popular?page=$page", headers)

    override fun popularMangaParse(response: Response): MangasPage = parseList(response)

    override fun latestUpdatesRequest(page: Int): Request = GET("$baseUrl/latest?page=$page", headers)

    override fun latestUpdatesParse(response: Response): MangasPage = parseList(response)

    override fun searchMangaRequest(
        page: Int,
        query: String,
        filters: FilterList,
    ): Request {
        val url = StringBuilder("$baseUrl/search?page=$page&q=$query")
        for (filter in filters) {
            when (filter) {
                is OrderFilter -> url.append("&order=${filter.state}")
                is SortFilter -> filter.state?.let { url.append("&sort=${it.index}${if (it.ascending) "a" else "d"}") }
                is AuthorFilter -> if (filter.state.isNotEmpty()) url.append("&author=${filter.state}")
                is CompletedFilter -> if (filter.state) url.append("&completed=1")
                is GenreGroup ->
                    for (genre in filter.state) {
                        when {
                            genre.isIncluded() -> url.append("&with=${genre.name}")
                            genre.isExcluded() -> url.append("&without=${genre.name}")
                        }
                    }
            }
        }
        return GET(url.toString(), headers)
    }

    override fun searchMangaParse(response: Response): MangasPage = parseList(response)

    private fun parseList(response: Response): MangasPage {
        val root = json.parseToJsonElement(response.body.string()).jsonObject
        val mangas =
            root["items"]!!.jsonArray.map { item ->
                val o = item.jsonObject
                SManga.create().apply {
                    url = o["url"]!!.jsonPrimitive.content
                    title = o["title"]!!.jsonPrimitive.content
                    o["cover"]?.let { thumbnail_url = baseUrl + it.jsonPrimitive.content }
                    memo = buildJsonObject { put("token", o["token"]?.jsonPrimitive?.content ?: "") }
                }
            }
        return MangasPage(mangas, root["next"]!!.jsonPrimitive.content.toBoolean())
    }

    // ---- filters ----

    override fun getFilterList(): FilterList =
        FilterList(
            Filter.Header("Filters apply together"),
            OrderFilter(),
            SortFilter(),
            Filter.Separator(),
            AuthorFilter(),
            CompletedFilter(),
            GenreGroup(),
        )

    class OrderFilter : Filter.Select<String>("Order", arrayOf("Latest", "A-Z", "Rating"))

    class SortFilter : Filter.Sort("Sort", arrayOf("Title", "Date"))

    class AuthorFilter : Filter.Text("Author")

    class CompletedFilter : Filter.CheckBox("Completed only")

    class GenreFilter(
        name: String,
    ) : Filter.TriState(name)

    class GenreGroup : Filter.Group<GenreFilter>("Genres", listOf(GenreFilter("Action"), GenreFilter("Drama"), GenreFilter("Comedy")))

    // ---- details and chapters ----

    private fun tokenOf(memo: JsonObject): String = memo["token"]?.jsonPrimitive?.content ?: ""

    /** The series called `dead` lives at an address nothing listens on. */
    private fun addressOf(
        path: String,
        query: String,
    ): String = if (path.startsWith("/series/dead")) "http://127.0.0.1:1$path" else "$baseUrl$path$query"

    override fun mangaDetailsRequest(manga: SManga): Request = GET(addressOf(manga.url, "?token=${tokenOf(manga.memo)}"), headers)

    override fun mangaDetailsParse(response: Response): SManga {
        val o = json.parseToJsonElement(response.body.string()).jsonObject
        // An extension's own time limit, which has nothing to do with the bridge call's.
        if ("ownTimeout" in o) runBlocking { withTimeout(50) { delay(10_000) } }
        // Code of the extension that is first needed after the site has answered.
        if ("late" in o) return SManga.create().apply { title = NeededLate.title() }
        return SManga.create().apply {
            // `url` is left unset on purpose, and so is `title` when the server leaves it out.
            o["title"]?.let { title = it.jsonPrimitive.content }
            author = o["author"]?.jsonPrimitive?.content
            artist = o["artist"]?.jsonPrimitive?.content
            description = o["description"]?.jsonPrimitive?.content
            genre = o["genres"]?.jsonArray?.joinToString(", ") { it.jsonPrimitive.content }
            status = SManga.ONGOING
            initialized = true
        }
    }

    override fun chapterListRequest(manga: SManga): Request = GET(addressOf("${manga.url}/chapters", "?token=${tokenOf(manga.memo)}"), headers)

    override fun chapterListParse(response: Response): List<SChapter> =
        json.parseToJsonElement(response.body.string()).jsonArray.map { item ->
            val o = item.jsonObject
            SChapter.create().apply {
                url = o["url"]!!.jsonPrimitive.content
                name = o["name"]!!.jsonPrimitive.content
                chapter_number = o["number"]?.jsonPrimitive?.content?.toFloat() ?: -1f
                scanlator = o["scanlator"]?.jsonPrimitive?.content
                date_upload = o["date"]?.jsonPrimitive?.content?.toLong() ?: 0L
                memo = buildJsonObject { put("token", o["token"]!!.jsonPrimitive.content) }
            }
        }

    /** Proves the host calls this hook: a chapter without a scanlator gets one. */
    @Suppress("OVERRIDE_DEPRECATION", "DEPRECATION")
    override fun prepareNewChapter(
        chapter: SChapter,
        manga: SManga,
    ) {
        if (chapter.scanlator.isNullOrBlank()) chapter.scanlator = "prepared"
    }

    // ---- pages ----

    override fun pageListRequest(chapter: SChapter): Request = GET("$baseUrl${chapter.url}/pages?token=${tokenOf(chapter.memo)}", headers)

    override fun pageListParse(response: Response): List<Page> =
        json.parseToJsonElement(response.body.string()).jsonArray.map { item ->
            val o = item.jsonObject
            Page(
                index = o["i"]!!.jsonPrimitive.content.toInt(),
                url = o["page"]?.jsonPrimitive?.content?.let { baseUrl + it } ?: "",
                imageUrl = o["image"]?.jsonPrimitive?.content?.let { baseUrl + it },
            )
        }

    override fun imageUrlRequest(page: Page): Request = GET(page.url, headers)

    override fun imageUrlParse(response: Response): String = baseUrl + json.parseToJsonElement(response.body.string()).jsonObject["image"]!!.jsonPrimitive.content
}

private object NeededLate {
    fun title() = "Late"
}

/** A second source, in another language, with no latest list and a settings screen. */
class ContractJapaneseSource : ContractSource("Contract Test JA", "ja", supportsLatest = false), ConfigurableSource {
    override val baseUrl: String
        get() = getSourcePreferences().getString("server_url", null)?.takeIf { it.isNotEmpty() } ?: super.baseUrl

    override fun setupPreferenceScreen(screen: PreferenceScreen) {
        EditTextPreference(screen.context).apply {
            key = "server_url"
            title = "Server URL"
            dialogTitle = "Server URL"
            dialogMessage = "Include http:// or https://"
            setDefaultValue("")
            summaryProvider = EditTextPreference.SimpleSummaryProvider.getInstance()
            setOnPreferenceChangeListener { _, newValue ->
                val text = newValue as? String ?: return@setOnPreferenceChangeListener false
                text.isEmpty() || text.startsWith("http://") || text.startsWith("https://")
            }
        }.also(screen::addPreference)

        SwitchPreferenceCompat(screen.context).apply {
            key = "high_quality"
            title = "High quality images"
            summaryOn = "Original"
            summaryOff = "Compressed"
            setDefaultValue(true)
        }.also(screen::addPreference)

        CheckBoxPreference(screen.context).apply {
            key = "show_extras"
            title = "Show extras"
            setDefaultValue(false)
        }.also(screen::addPreference)

        ListPreference(screen.context).apply {
            key = "mirror"
            title = "Mirror"
            dialogTitle = "Select mirror"
            entries = arrayOf("Auto", "EU", "US")
            entryValues = arrayOf("auto", "eu", "us")
            setDefaultValue("auto")
            summary = "Current: %s"
        }.also(screen::addPreference)

        MultiSelectListPreference(screen.context).apply {
            key = "languages"
            title = "Languages"
            dialogTitle = "Languages"
            entries = arrayOf("English", "Japanese", "French")
            entryValues = arrayOf("en", "ja", "fr")
            setDefaultValue(setOf("en"))
        }.also(screen::addPreference)

        PreferenceCategory(screen.context).apply {
            title = "Advanced"
            addPreference(
                Preference(screen.context).apply {
                    key = "about_note"
                    title = "Note"
                    summary = "Self-hosted settings"
                },
            )
        }.also(screen::addPreference)
    }
}

/** A source that cannot be browsed; the bridge must skip it and count it. */
class NotBrowsableSource : Source {
    override val id: Long = 42L
    override val name: String = "Not browsable"
    override val supportsLatest: Boolean = false

    override suspend fun getPopularManga(page: Int): MangasPage = throw UnsupportedOperationException()

    override suspend fun getLatestUpdates(page: Int): MangasPage = throw UnsupportedOperationException()

    override suspend fun getSearchManga(
        page: Int,
        query: String,
        filters: FilterList,
    ): MangasPage = throw UnsupportedOperationException()

    override suspend fun getMangaUpdate(
        manga: SManga,
        chapters: List<SChapter>,
        fetchDetails: Boolean,
        fetchChapters: Boolean,
    ): SMangaUpdate = throw UnsupportedOperationException()

    override suspend fun getPageList(chapter: SChapter): List<Page> = throw UnsupportedOperationException()
}
