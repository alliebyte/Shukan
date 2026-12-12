// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.UpdateStrategy
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import shukan.host.ExtensionInfo

/*
 * The shared types of docs/bridge-contract.md section 4, in both directions.
 * Absent optional values are left out of the JSON (not written as null).
 */

private val statusNames =
    listOf("unknown", "ongoing", "completed", "licensed", "publishingFinished", "cancelled", "onHiatus")

private val updateStrategyNames =
    mapOf(
        UpdateStrategy.ALWAYS_UPDATE to "alwaysUpdate",
        UpdateStrategy.ONLY_FETCH_ONCE to "onlyFetchOnce",
    )

/** Reads a Kotlin `lateinit` property that an extension may have left unset. */
private inline fun <T> unsetAsNull(read: () -> T): T? =
    try {
        read()
    } catch (_: UninitializedPropertyAccessException) {
        null
    }

/** `url` and `title` of a series are `lateinit` in Mihon's model; an extension may not have set them. */
internal fun SManga.urlOrNull(): String? = unsetAsNull { url }

internal fun SManga.titleOrNull(): String? = unsetAsNull { title }

private fun kotlinx.serialization.json.JsonObjectBuilder.putIfNotNull(
    key: String,
    value: String?,
) {
    if (value != null) put(key, value)
}

internal fun ExtensionInfo.toJson(): JsonObject =
    buildJsonObject {
        put("packageName", packageName)
        put("versionName", versionName)
        versionCode?.let { put("versionCode", it) }
        putIfNotNull("extensionLib", extensionLib)
        put("nsfw", nsfw)
        put("entryClass", entryClass)
        putIfNotNull("signingKey", signingKey)
    }

internal fun CatalogueSource.toSourceInfoJson(): JsonObject =
    buildJsonObject {
        put("id", id.toString())
        put("name", name)
        put("lang", lang)
        put("supportsLatest", supportsLatest)
        val baseUrl = (this@toSourceInfoJson as? HttpSource)?.let { runCatching { it.baseUrl }.getOrNull() }?.takeIf { it.isNotEmpty() }
        putIfNotNull("baseUrl", baseUrl)
        put("isConfigurable", this@toSourceInfoJson is ConfigurableSource)
    }

internal fun SManga.toJson(): JsonObject =
    buildJsonObject {
        put("url", unsetAsNull { url } ?: "")
        put("title", unsetAsNull { title } ?: "")
        putIfNotNull("thumbnailUrl", thumbnail_url)
        putIfNotNull("artist", artist)
        putIfNotNull("author", author)
        putIfNotNull("description", description)
        put("genres", JsonArray(getGenres().orEmpty().map { JsonPrimitive(it) }))
        put("status", statusNames.getOrElse(status) { "unknown" })
        put("updateStrategy", updateStrategyNames.getValue(update_strategy))
        put("initialized", initialized)
        put("memo", memo)
    }

internal fun SChapter.toJson(): JsonObject =
    buildJsonObject {
        put("url", unsetAsNull { url } ?: "")
        put("name", unsetAsNull { name } ?: "")
        put("chapterNumber", chapter_number)
        putIfNotNull("scanlator", scanlator)
        put("dateUpload", date_upload)
        put("memo", memo)
    }

internal fun Page.toJson(): JsonObject =
    buildJsonObject {
        put("index", index)
        put("url", url)
        putIfNotNull("imageUrl", imageUrl)
    }

internal fun MangasPage.toJson(): JsonObject =
    buildJsonObject {
        put("mangas", JsonArray(mangas.map { it.toJson() }))
        put("hasNextPage", hasNextPage)
    }

internal fun mangaFromJson(
    json: JsonObject,
    path: String,
): SManga =
    SManga.create().apply {
        url = json.requireString("url", "$path.url")
        title = json.optString("title", "$path.title") ?: ""
        thumbnail_url = json.optString("thumbnailUrl", "$path.thumbnailUrl")
        artist = json.optString("artist", "$path.artist")
        author = json.optString("author", "$path.author")
        description = json.optString("description", "$path.description")
        val genres = json.optArray("genres", "$path.genres")
        genre =
            genres
                ?.map { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content ?: throw BridgeException.invalid("$path.genres", "must hold strings") }
                ?.joinToString(", ")
        status =
            json.optString("status", "$path.status")?.let { name ->
                statusNames.indexOf(name).takeIf { it >= 0 }
                    ?: throw BridgeException.invalid("$path.status", "has an unknown value \"$name\"")
            } ?: SManga.UNKNOWN
        update_strategy =
            json.optString("updateStrategy", "$path.updateStrategy")?.let { name ->
                updateStrategyNames.entries.firstOrNull { it.value == name }?.key
                    ?: throw BridgeException.invalid("$path.updateStrategy", "has an unknown value \"$name\"")
            } ?: UpdateStrategy.ALWAYS_UPDATE
        initialized = json.optBoolean("initialized", false, "$path.initialized")
        memo = json.optObject("memo", "$path.memo") ?: JsonObject(emptyMap())
    }

internal fun chapterFromJson(
    json: JsonObject,
    path: String,
): SChapter =
    SChapter.create().apply {
        url = json.requireString("url", "$path.url")
        name = json.optString("name", "$path.name") ?: ""
        chapter_number = json.optDouble("chapterNumber", "$path.chapterNumber")?.toFloat() ?: -1f
        scanlator = json.optString("scanlator", "$path.scanlator")
        date_upload = json.optLong("dateUpload", "$path.dateUpload") ?: 0L
        memo = json.optObject("memo", "$path.memo") ?: JsonObject(emptyMap())
    }

internal fun pageFromJson(
    json: JsonObject,
    path: String,
): Page =
    Page(
        index = json.requireInt("index", "$path.index"),
        url = json.optString("url", "$path.url") ?: "",
        imageUrl = json.optString("imageUrl", "$path.imageUrl"),
    )
