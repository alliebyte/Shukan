// SPDX-License-Identifier: MPL-2.0
package shukan.bench

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Rect
import android.util.Base64
import app.cash.quickjs.QuickJs
import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.source.model.Filter
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.online.HttpSource
import eu.kanade.tachiyomi.util.asJsoup
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.Headers
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * An invented extension for tools/java-bench, written the way common Mihon extensions are: an HTML
 * catalogue read with Jsoup selectors, a JSON search API read with kotlinx.serialization, a long
 * chapter table with dates, page lists that are plain, encrypted (AES, as many readers do) or made
 * by a script, and an image interceptor that puts shuffled tiles back in order.
 */
class BenchSource : HttpSource() {
    override val name = "Bench"
    override val lang = "en"
    override val supportsLatest = true
    override val baseUrl: String get() = System.getProperty("shukan.bench.baseUrl", "http://127.0.0.1:18794")

    private val json = Json { ignoreUnknownKeys = true }

    override val client: OkHttpClient by lazy { network.client.newBuilder().addInterceptor(::unshuffle).build() }

    override fun headersBuilder(): Headers.Builder = super.headersBuilder().add("Referer", "$baseUrl/")

    override fun popularMangaRequest(page: Int): Request = GET("$baseUrl/list.html?page=$page", headers)

    override fun popularMangaParse(response: Response): MangasPage {
        val document = response.asJsoup()
        val mangas = document.select("div.page-listing-item div.manga-item").map { element ->
            SManga.create().apply {
                val link = element.selectFirst("h3.title a, div.post-title a")!!
                setUrlWithoutDomain(link.absUrl("href"))
                title = link.text()
                thumbnail_url = element.selectFirst("img[data-src]")?.absUrl("data-src")
            }
        }
        return MangasPage(mangas, document.selectFirst("ul.pagination li.next:not(.disabled) > a") != null)
    }

    override fun latestUpdatesRequest(page: Int): Request = popularMangaRequest(page)

    override fun latestUpdatesParse(response: Response): MangasPage = popularMangaParse(response)

    override fun searchMangaRequest(page: Int, query: String, filters: FilterList): Request {
        val url = "$baseUrl/api/search.json".toHttpUrl().newBuilder()
            .addQueryParameter("q", query).addQueryParameter("page", page.toString())
        filters.filterIsInstance<GenreList>().flatMap { it.state }.filter { it.isIncluded() }
            .forEach { url.addQueryParameter("genre[]", it.name) }
        return GET(url.build(), headers)
    }

    override fun searchMangaParse(response: Response): MangasPage {
        val result = json.decodeFromString<SearchDto>(response.body.string())
        return MangasPage(
            result.data.map { item ->
                SManga.create().apply {
                    url = "/series/${item.slug}"
                    title = item.titles.firstOrNull { it.language == "en" }?.name ?: item.slug
                    thumbnail_url = "$baseUrl/covers/${item.cover}"
                    genre = item.genres.joinToString { it.name }
                }
            },
            result.meta.page < result.meta.last,
        )
    }

    class Genre(name: String) : Filter.TriState(name)

    class Author : Filter.Text("Author")

    class GenreList : Filter.Group<Genre>("Genres", List(40) { Genre("Genre $it") })

    override fun getFilterList() = FilterList(GenreList(), Author())

    override fun mangaDetailsParse(response: Response): SManga {
        val document = response.asJsoup()
        return SManga.create().apply {
            title = document.selectFirst("div.post-title h1")!!.text()
            author = document.select("div.author-content > a").joinToString { it.text() }
            genre = document.select("div.genres-content a").joinToString { it.text() }
            description = document.select("div.summary__content p").joinToString("\n\n") { it.text() }
            status = if (document.select("div.post-status:contains(OnGoing)").isNotEmpty()) SManga.ONGOING else SManga.COMPLETED
            thumbnail_url = document.selectFirst("div.summary_image img")?.absUrl("data-src")
        }
    }

    private val dates = SimpleDateFormat("MMMM d, yyyy", Locale.ENGLISH)
    private val number = Regex("""chapter\s+(\d+(?:\.\d+)?)""", RegexOption.IGNORE_CASE)

    override fun chapterListParse(response: Response): List<SChapter> =
        response.asJsoup().select("li.wp-manga-chapter").map { row ->
            SChapter.create().apply {
                val link = row.selectFirst("a")!!
                setUrlWithoutDomain(link.absUrl("href"))
                name = link.text()
                chapter_number = number.find(name)?.groupValues?.get(1)?.toFloat() ?: -1f
                date_upload = runCatching { dates.parse(row.select("span.chapter-release-date").text())!!.time }.getOrDefault(0L)
            }
        }

    override fun pageListParse(response: Response): List<Page> {
        val document = response.asJsoup()
        val script = document.select("script").map { it.data() }.first { "chapter_data" in it || "eval(" in it }
        if ("eval(" in script) {
            val images = QuickJs.create().use { it.evaluate("$script;JSON.stringify(images)") } as String
            return json.decodeFromString<List<String>>(images).mapIndexed { i, url -> Page(i, imageUrl = url) }
        }
        val data = Regex("""chapter_data\s*=\s*"([^"]+)"""").find(script)!!.groupValues[1]
        val bytes = Base64.decode(data, Base64.DEFAULT)
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec("0123456789abcdef".toByteArray(), "AES"), IvParameterSpec(bytes, 0, 16))
        val plain = cipher.doFinal(bytes, 16, bytes.size - 16).decodeToString()
        return json.decodeFromString<List<PageDto>>(plain).map { Page(it.index, imageUrl = baseUrl + it.source) }
    }

    override fun imageUrlParse(response: Response): String = throw UnsupportedOperationException()

    /** An image marked "#shuffled" is cut into 4 x 6 tiles in reverse order. */
    private fun unshuffle(chain: Interceptor.Chain): Response {
        val response = chain.proceed(chain.request())
        if (chain.request().url.queryParameter("shuffled") == null) return response
        val source = response.body.use { BitmapFactory.decodeStream(it.byteStream()) }!!
        val result = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(result)
        val width = source.width / 4
        val height = source.height / 6
        for (i in 0 until 24) {
            val from = 23 - i
            canvas.drawBitmap(
                source,
                Rect(from % 4 * width, from / 4 * height, (from % 4 + 1) * width, (from / 4 + 1) * height),
                Rect(i % 4 * width, i / 4 * height, (i % 4 + 1) * width, (i / 4 + 1) * height),
                null,
            )
        }
        val output = ByteArrayOutputStream()
        result.compress(Bitmap.CompressFormat.JPEG, 90, output)
        return response.newBuilder().body(output.toByteArray().toResponseBody("image/jpeg".toMediaType())).build()
    }
}

@Serializable
class SearchDto(val data: List<SeriesDto>, val meta: MetaDto)

@Serializable
class MetaDto(val page: Int, @SerialName("last_page") val last: Int)

@Serializable
class SeriesDto(
    val id: Long,
    val slug: String,
    val titles: List<TitleDto>,
    val cover: String,
    val genres: List<GenreDto> = emptyList(),
    val rating: Double? = null,
    val summary: String? = null,
)

@Serializable
class TitleDto(val language: String, val name: String)

@Serializable
class GenreDto(val id: Int, val name: String)

@Serializable
class PageDto(val index: Int, val source: String)
