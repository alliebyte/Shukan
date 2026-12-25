# Notices: code in `host/` that is not Shūkan's own

Shūkan's own code is MPL-2.0 (files carry an `SPDX-License-Identifier` line). This
folder also holds code copied from other projects. This file records where each piece
came from, so that its licence can be honoured and the copies can be compared with
upstream later.

The licence check listed in the project plan is still open. What is written below is what
the files and repositories themselves say, not a legal conclusion.

## Copied from Suwayomi-Server

- Repository: <https://github.com/Suwayomi/Suwayomi-Server>
- Commit: `d4f88a34c4a885b801822a772586f196beea144f` (2026-10-08)
- Repository licence: **Mozilla Public License 2.0**. Only one of the Kotlin files below
  carries its own MPL header; the rest take the repository's licence. Many of them
  originate in Mihon / Tachiyomi, which is Apache-2.0. Per-file status has not been
  verified individually.
- Files must stay under the MPL-2.0 terms: changes to them are published with the
  repository, and the origin stays recorded here.

### Mihon extension API and network helpers

Copied unchanged from `server/src/main/kotlin/` unless listed under "Changed" below
(31 files, same paths under `host/src/main/kotlin/`):

- `eu/kanade/tachiyomi/network/HttpException.kt`
- `eu/kanade/tachiyomi/network/MemoryCookieJar.kt`
- `eu/kanade/tachiyomi/network/OkHttpExtensions.kt`
- `eu/kanade/tachiyomi/network/ProgressListener.kt`
- `eu/kanade/tachiyomi/network/ProgressResponseBody.kt`
- `eu/kanade/tachiyomi/network/Requests.kt`
- `eu/kanade/tachiyomi/network/interceptor/RateLimitInterceptor.kt`
- `eu/kanade/tachiyomi/network/interceptor/SpecificHostRateLimitInterceptor.kt`
- `eu/kanade/tachiyomi/network/interceptor/UncaughtExceptionInterceptor.kt`
- `eu/kanade/tachiyomi/network/interceptor/UserAgentInterceptor.kt`
- `eu/kanade/tachiyomi/source/CatalogueSource.kt`
- `eu/kanade/tachiyomi/source/ConfigurableSource.kt`
- `eu/kanade/tachiyomi/source/PreferenceScreen.kt`
- `eu/kanade/tachiyomi/source/Source.kt`
- `eu/kanade/tachiyomi/source/SourceFactory.kt`
- `eu/kanade/tachiyomi/source/UnmeteredSource.kt`
- `eu/kanade/tachiyomi/source/model/Filter.kt`
- `eu/kanade/tachiyomi/source/model/FilterList.kt`
- `eu/kanade/tachiyomi/source/model/MangasPage.kt`
- `eu/kanade/tachiyomi/source/model/Page.kt`
- `eu/kanade/tachiyomi/source/model/SChapter.kt`
- `eu/kanade/tachiyomi/source/model/SChapterImpl.kt`
- `eu/kanade/tachiyomi/source/model/SManga.kt`
- `eu/kanade/tachiyomi/source/model/SMangaImpl.kt`
- `eu/kanade/tachiyomi/source/model/SMangaUpdate.kt`
- `eu/kanade/tachiyomi/source/model/UpdateStrategy.kt`
- `eu/kanade/tachiyomi/source/online/HttpSource.kt`
- `eu/kanade/tachiyomi/source/online/ParsedHttpSource.kt`
- `eu/kanade/tachiyomi/source/online/ResolvableSource.kt`
- `eu/kanade/tachiyomi/util/JsoupExtensions.kt`
- `eu/kanade/tachiyomi/util/lang/CoroutinesExtensions.kt`

Changed: in `CatalogueSource.kt`, `SChapterImpl.kt`, `SMangaImpl.kt` and `HttpSource.kt`
the import `suwayomi.tachidesk.manga.impl.util.lang.*` was replaced by
`shukan.host.compat.*`. Nothing else was edited.

### Helpers

From `server/src/main/kotlin/suwayomi/tachidesk/manga/impl/util/lang/`, moved to
`host/src/main/kotlin/shukan/host/compat/` with only the `package` line changed:

- `RxCoroutineBridge.kt` (itself taken from TachiyomiEH/SY by Suwayomi; the file says so)
- `JsonObject.kt`

### Android classes

From `AndroidCompat/src/main/java/`, same paths under `host/src/main/java/`. Most are
derived from the Android Open Source Project and carry its Apache-2.0 header:

- `android/net/Uri.java`, `libcore/net/UriCodec.java`
- `android/content/SharedPreferences.java`
- `android/os/Parcelable.java`
- `android/annotation/NonNull.java`, `android/annotation/Nullable.java`

## Written for Shūkan (MPL-2.0)

Everything else under `host/src`: the stand-ins for `Context`, `ContextWrapper`,
`Application`, `Activity`, `Intent`, `Bundle`, `Parcel`, `StrictMode`, `Environment`, `Log`, `SystemClock`
and `androidx.preference`, the `NetworkHelper` and `CloudflareInterceptor`, and the code in
`shukan/host/`. The Android stand-ins copy Android's *signatures* (extensions are compiled
against them) but not Android's code.

## Libraries

Resolved by Gradle, not copied. Versions follow Suwayomi-Server's `gradle/libs.versions.toml`
at the commit above, because Mihon extensions are built against those.

| Library | Version | Note |
|---|---|---|
| Kotlin standard library | 2.4.21 | |
| kotlinx.coroutines | 1.11.0 | |
| kotlinx.serialization (json, json-okio) | 1.11.0 | |
| OkHttp | 5.5.0 | its major version is locked by the extensions |
| Brotli decoder in Java (`org.brotli:dec`) | 0.1.2 | only used where the system's decoder is missing |
| Okio | 3.18.2 | |
| Jsoup | 1.23.2 | |
| RxJava | 1.3.8 | older extensions still use it |
| Injekt, null2264's fork (`injekt-koin`) | `ee267b2e27` | fetched from JitPack |
| Koin core | 4.0.0 | comes with the Injekt fork |

`okhttp-brotli` is replaced by `src/main/kotlin/okhttp3/brotli/Brotli.kt` (the system's decoder).
`okhttp-zstd` brings a native library with no iOS build; see `README.md`.


### APK conversion

- [dex2jvm](https://github.com/kksimp/dex2jvm/tree/6041373e6403cf4f742fd3198b8328c1bcc53b9b), Apache-2.0. The pinned jar in `libs/` was built from the unmodified `src/main/java` with `javac --release 17` and includes `src/main/resources`. The jar SHA-256 is `3d5576208b3129e55f26894cf2a32fabd8fc2f61d4830165970f5d0cef4cbaae`. See [license](licenses/dex2jvm-LICENSE.txt) and [upstream notice](licenses/dex2jvm-NOTICE.txt).
- [Android APK Signature Scheme verifier, 9.2.0](https://android.googlesource.com/platform/tools/apksig/), Apache-2.0. See [license](licenses/apksig-LICENSE.txt).
