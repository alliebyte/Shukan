# Bridge contract: Swift app ↔ Kotlin extension host

<!-- On-demand reference (670+ lines). Read only the section(s) your task touches using the index below. -->

**Status: APPROVED on 2026-10-09 (milestone M3a), contract version 1.** Choices carrying trade-offs are numbered **D1–D9** ([§10](#10-decisions)).

**Section Index (read only what you need):**
- `§1` Scope & boundaries (L14) · `§2` Transport, concurrency & cancelling (L46) · `§3` JSON conventions (L124)
- `§4` Shared types: ExtensionInfo, SourceInfo, Manga, Chapter, Page, Filter, Preference (L136)
- `§5` Methods: Host, Cookies, Extensions, Sources, Images (L261) · `§6` Errors (L416)
- `§7` Swift side: Transport, `ExtensionService`, PageImageProvider, WebViews §7.4 (L461)
- `§8` Testing & fixtures (L576) · `§9` Compatibility sweep (L636) · `§10` Decisions (L649) · `§11` Change history (L663)

## 1. What this is

Shūkan's architecture is "Java is only an extension sandbox, everything else is native Swift". The
**bridge** is the one door between the two halves. Swift asks "extension X: give me page 2 of the
popular titles", the Kotlin host in `host/` runs the Mihon extension, and the answer comes back as
JSON.

This document is the single source of truth for that door: the methods, the exact JSON, the errors,
and how both ends are tested. If the code and this document disagree, the code is wrong or this
document gets a revision, never silently the code.

### In the bridge

Loading an extension jar, listing its sources, popular / latest / search (with filters), series
details plus chapter list, a chapter's page list, fetching one image, building web URLs, and the
site cookies the host keeps (M10a).

Cloudflare solving and `android.webkit.WebView` (M10a) do not go through `Bridge.call`: they use a
second channel in which the host asks the app for web views ([§7.4](#74-web-views-the-second-channel-m10a)).

### Not in the bridge (stays native Swift)

Reading a repository index, downloading and verifying jars (M6), the library, database, history,
downloads, reader, trackers, sync. The host never touches any of that and never sees app state
except what a call passes in.

### Reserved, not part of contract version 1

None at the moment. Per-extension settings arrived in M10c, and Cloudflare solving and `WebView` in
M10a (§7.4). A later feature that needs something new arrives through a contract revision when its
milestone starts.

## 2. Transport

### 2.1 One call, one JSON string in, one JSON string out (D1)

The Java side exposes exactly one static method:

```java
package shukan.host;
public final class Bridge {
    public static String call(String requestJson);   // never throws; always returns JSON
}
```

A **request** is:

```json
{ "id": "c-17", "method": "source.popular", "args": { "sourceId": "1234567890", "page": 1 } }
```

A **response** is exactly one of:

```json
{ "id": "c-17", "ok": { "mangas": [], "hasNextPage": false }, "elapsedMs": 812 }
```
```json
{ "id": "c-17", "error": { "code": "http", "message": "…", "status": 503 }, "elapsedMs": 233 }
```

- The native transport passes the same documents as UTF-8 bytes through `Bridge.callUtf8(byte[]): byte[]`,
  which calls `call` and does nothing else. JNI's string functions use a modified UTF-8 that mangles
  characters outside the Basic Multilingual Plane (an emoji in a title), so strings never cross JNI.
- `id` is chosen by Swift (any non-empty string, unique among calls in flight) and echoed back. It is
  how `host.cancel` names a call and how logs are matched up.
- `elapsedMs` is the time spent inside the host. It is there so M15 can measure how slow the
  interpreter is without extra tooling.
- `Bridge.call` catches everything. A Kotlin `Throwable` becomes an `error` response; the app never
  sees a JNI exception from a normal failure.
- Why a single request string rather than `call(method, args)`: a request is then one self-contained
  document, which is exactly what a test fixture is (see [§8](#8-how-it-is-tested)).

### 2.2 Concurrency and cancelling (D2)

- Calls **may overlap**. The reader preloads several pages at once and the Updates screen will
  refresh several series at once, so one-call-at-a-time is not enough.
- Each call blocks its worker thread in the glue until the answer is ready. No thread of the app waits:
  the glue hands the answer to a function, which resumes the Swift task.
- `host.cancel {"target": "<id>"}` cancels the call with that `id`. The cancelled call returns
  `error.code = "cancelled"`. Cancelling an unknown or finished `id` is not an error (it returns
  `{"cancelled": false}`). A cancel can overtake a call that still waits for a worker: the host remembers
  unknown ids, so such a call answers `cancelled` when it arrives. So do not use an id twice. Swift calls it when a `Task` is cancelled, for example when the user leaves
  a screen.
- Control calls (`host.cancel`) are served by a worker of their own so they never queue behind slow
  calls.
- The host limits each call other than `host.cancel` to 120 seconds of dispatched work. Set the JVM
  property `shukan.callTimeoutMs` to a positive number of milliseconds to override the default.
  The deadline stops waiting for the result and cancels the coroutine and its tracked network
  requests. The host answers `error.code = "timeout"`. Code that ignores cancellation can keep
  running on its host thread. Waiting in the native worker queue is outside this limit.
- **Cancelling is real, not polite.** Many extensions read the network with a blocking call that a
  cancelled coroutine cannot interrupt. So the host runs each call's work on its own threads, hands the
  answer back to the waiting thread the moment the call is cancelled, and cancels every network
  request that call has in flight, which closes the socket and frees the blocked thread. (Found in
  M3b: the first version waited for the slow server, 4.4 s instead of 0.4 s.)

**What this means for the C glue (`ShukanJava.c`).** Today it runs every call on one Java thread under
one lock and writes the answer into a caller-supplied fixed buffer (`shukan_java_popular`). Contract
version 1 needs: a small **pool of worker threads** created by the glue and attached to the VM (so a
call never runs on, or blocks, an ordinary Swift thread), a queue in front of them, and a response
that is **allocated by the glue and freed by the caller**
(`shukan_java_call(const char *request, char **response)`), because a chapter list can be hundreds
of kilobytes. Pool size: **4**, growing to 24 while calls are waiting (a few calls to a site that does
not answer would otherwise hold up every other source) and back after 20 idle seconds. The
pool's threads only wait: **extension code runs on the host's own threads with 16 MB stacks**
(Java code such as Jsoup recurses deeply), so the glue does not need to provide big stacks for it.

### 2.3 Threads on the Kotlin side

Each call runs on its worker thread through `runBlocking`, as `popular` does today. The host keeps
its state (loaded extensions, the OkHttp client, cookies) in thread-safe maps. Loading the same
extension twice at once is serialised per extension.

## 3. JSON conventions

| Rule | Detail |
|---|---|
| Encoding | UTF-8. Names are `camelCase`. |
| IDs | **Source IDs are strings** holding the decimal number (D3). Mihon's IDs are 63-bit and not exactly representable in JavaScript or `jq`; strings cannot be silently corrupted by any tool. Swift wraps them in `struct SourceID: Hashable { let rawValue: String }`. |
| Dates | Integer **milliseconds since 1970-01-01 UTC**. `0` means "unknown", as in Mihon. |
| Enums | Strings, never numbers (`"ongoing"`, not `1`), so fixtures read well and an unknown value can be told apart from a wrong one. |
| Absent values | An optional field with no value is **omitted** in responses. In requests both omitted and `null` are accepted. |
| Unknown fields | **Ignored by both sides.** Adding an optional field is therefore not a breaking change. |
| Round-tripping | Objects the app passes back in (`Manga`, `Chapter`, `Page`) must carry **every field exactly as received**, including `memo`. Attempt one lost `memo` in the Swift layer and broke one extension's page list; the sweeps could not catch it because they never crossed Swift. This is why the sweep here goes through the bridge ([§9](#9-the-compatibility-sweep)). |

## 4. Shared types

### ExtensionInfo
```json
{ "packageName": "eu.kanade.tachiyomi.extension.en.example",
  "versionName": "1.6.1",
  "versionCode": 106001,
  "extensionLib": "1.6",
  "nsfw": false,
  "entryClass": "eu.kanade.tachiyomi.extension.en.example.Example",
  "signingKey": "0123456789abcdeffedcba98765432100123456789abcdeffedcba9876543210" }
```
Read from the jar's `AndroidManifest.xml`. `nsfw` is the manifest flag `tachiyomi.extension.nsfw`.
`versionCode` is the manifest's `android:versionCode`. `extensionLib` and `versionCode` are omitted
if the manifest has none.

`signingKey` is the SHA-256 of the certificate the jar is signed with, as 64 lowercase hex digits
(the same form as a repository index's `signingKey`). It is omitted for an unsigned jar.
`extension.convertApk` reports the verified APK's certificate. The converted jar has no signature.

### SourceInfo
```json
{ "id": "1234567890123456789", "name": "Example Comics", "lang": "en",
  "supportsLatest": true, "baseUrl": "https://comics.example.org", "isConfigurable": false }
```
`lang` is whatever the extension says (`"en"`, `"all"`, `"multi"`, …). `baseUrl` is omitted for sources
that are not HTTP sources or whose `baseUrl` is empty or unavailable before configuration. `isConfigurable` is true if the source has a settings screen
(`source.preferences` and `source.setPreference`).

### Manga
```json
{ "url": "/series/example", "title": "Example", "thumbnailUrl": "https://…/c.jpg",
  "artist": "…", "author": "…", "description": "…",
  "genres": ["Action", "Drama"], "status": "ongoing",
  "updateStrategy": "alwaysUpdate", "initialized": true, "memo": {} }
```
- `url` is the site-relative address the extension uses to identify the series; with the source ID it
  is the series' identity everywhere in the app (plan §6.5).
- `genres` is an array. The host joins it with `", "` for Mihon's `genre` string and splits it with
  Mihon's own `getGenres()`.
- `status`: `unknown`, `ongoing`, `completed`, `licensed`, `publishingFinished`, `cancelled`,
  `onHiatus` (Mihon's 0-6).
- `updateStrategy`: `alwaysUpdate` or `onlyFetchOnce`.
- `memo` is a JSON object the extension may fill with anything. The app **never reads it and always
  passes it back unchanged**.

### Chapter
```json
{ "url": "/chapters/ch-12", "name": "Chapter 12", "chapterNumber": 12.0,
  "scanlator": "Group", "dateUpload": 1760000000000, "memo": {} }
```
`chapterNumber` is `-1` when the extension does not know it. (Mihon's app then runs a
chapter-number recogniser over the name. That is the app's job, not the bridge's, and it belongs to
M8/M12. See the note under `source.mangaUpdate`.)

### Page
```json
{ "index": 0, "url": "https://…/page-page-1.html", "imageUrl": "https://…/0.jpg" }
```
`imageUrl` may be missing: some sources need a second request to find the image. `source.pageImage`
resolves it. Mihon's `Page.uri` (an Android `Uri` used only by local-file sources) is **not
carried**; no network extension is known to use it.

### MangaPage
```json
{ "mangas": [ /* Manga */ ], "hasNextPage": true }
```

### Filter
The filters an extension offers, as a tree. One JSON shape per Mihon filter class:

| `type` | Extra fields | `state` is |
|---|---|---|
| `header` | none | (no state) |
| `separator` | none | (no state) |
| `select` | `values: [string]` | integer index |
| `text` | none | string |
| `checkbox` | none | boolean |
| `tristate` | none | `0` ignore, `1` include, `2` exclude |
| `group` | `children: [Filter]` | (state is in the children) |
| `sort` | `values: [string]` | `null`, or `{ "index": 2, "ascending": false }` |
| `unknown` | none | (ignored; an extension-defined class the host cannot describe) |

```json
[ { "type": "header", "name": "Filters are ignored with a text search" },
  { "type": "select", "name": "Order", "values": ["Latest", "A-Z"], "state": 0 },
  { "type": "group", "name": "Genres", "children": [
      { "type": "tristate", "name": "Action", "state": 0 } ] } ]
```
To search with filters the app sends the **same tree back with the `state` values it wants**. The host
creates a fresh `getFilterList()` and copies the states over **by position**, checking that `type`
and `name` agree; a mismatch is `invalidArguments`. (A Mihon `FilterList` is stateful and
extension-owned, so the host never keeps one between calls.)

### Preference
An extension's settings screen, flattened into a list of data-only preference objects. Nested
`PreferenceGroup`s are flattened in order (a nested group with a non-empty title emits a
non-editable `info` entry before its children).

Every preference has `type`, `enabled` (boolean), and `visible` (boolean), plus optional `key`,
`title`, and `summary` (omitted when null; `key` is also omitted when empty). `summary` is already
resolved by the host (`SummaryProvider`, `summaryOn`/`summaryOff`, or `%s` substitution on
`ListPreference`).

| `type` | AndroidX class | Extra fields | `value` is |
|---|---|---|---|
| `switch` | `SwitchPreferenceCompat` (or other `TwoStatePreference`) | none | boolean |
| `checkbox` | `CheckBoxPreference` | none | boolean |
| `text` | `EditTextPreference` | optional `dialogTitle`, `dialogMessage` | string (omitted if unset) |
| `list` | `ListPreference` | `entries: [string]`, `entryValues: [string]`, optional `dialogTitle`, `dialogMessage` | string (omitted if unset) |
| `multiSelect` | `MultiSelectListPreference` | `entries: [string]`, `entryValues: [string]`, optional `dialogTitle`, `dialogMessage` | `[string]` (sorted) |
| `info` | any other `Preference` | none | (no value) |

```json
[ { "type": "text", "key": "server_url", "title": "Server URL",
    "summary": "https://comics.example.org", "enabled": true, "visible": true,
    "dialogTitle": "Server URL", "dialogMessage": "Include http:// or https://",
    "value": "https://comics.example.org" },
  { "type": "switch", "key": "high_quality", "title": "High quality images",
    "enabled": true, "visible": true, "value": true },
  { "type": "list", "key": "mirror", "title": "Mirror", "summary": "EU",
    "enabled": true, "visible": true, "entries": ["Auto", "EU"], "entryValues": ["auto", "eu"],
    "value": "eu" } ]
```

## 5. Methods

All `args` below are objects. "→" shows the `ok` value. Unless noted, a missing required argument is
`invalidArguments`.

### Host

| Method | Args | → |
|---|---|---|
| `host.init` | `dataDirectory`: folder the host may write to; `contractVersion`: the version the app speaks; optional `persistentDirectory`: a folder kept across launches, where the host keeps its cookies (M10a; without it cookies last for the process only) | `{ "contractVersion": 1, "hostVersion": "0.1.3", "java": "17.0.20.1" }` |
| `host.cancel` | `target`: the `id` of a call | `{ "cancelled": true }` |

`host.init` is called once per process before anything else; any other method before it gives
`notInitialized`. If the app's `contractVersion` is not the host's, `host.init` fails with
`contractMismatch` and says both numbers, so a stale jar can never talk to a newer app silently.

### Cookies (M10a)

The host keeps one cookie jar for all extensions (Android's `CookieManager` and OkHttp's cookie jar
are the same store). With `persistentDirectory` it is saved to `cookies.json` there, session cookies
included, so a login made in the app's website view survives a restart.

| Method | Args | → |
|---|---|---|
| `cookies.get` | `url` | `{ "cookies": [Cookie] }`: the cookies that would be sent to `url` |
| `cookies.set` | `cookies`: `[Cookie]`; optional `userAgent`: the User-Agent of the browser the cookies came from | `{ "stored": <count> }` |
| `cookies.clear` | | `{ "cleared": true }` |

A `Cookie` is `{ "name", "value", "domain", "path", "hostOnly", "secure", "httpOnly", "expiresAt"? }`:
`domain` without a leading dot, `expiresAt` in milliseconds and left out for a session cookie.
When `cookies.set` stores a `cf_clearance` cookie and has a `userAgent`, the host records that
User-Agent for the cookie's site, as it does after solving a check itself (§6), so the cookie is
honoured.

### Extensions

| Method | Args | → |
|---|---|---|
| `extension.inspect` | `jar`: absolute path | `ExtensionInfo`. Reads the manifest and checks the jar's signature; **runs no extension code**. Used by the installer (M6) to check a downloaded jar before keeping it. |
| `extension.convertApk` | `apk`, `jar`, `cache`: absolute paths; expected `signingKey`, `packageName`, `versionCode` | `ExtensionInfo` from the verified APK. Writes the jar only when the expected signer, package and version all match. Runs no extension code. |
| `extension.load` | `jar`; optional `sha256` | `{ "extension": ExtensionInfo, "sources": [SourceInfo], "skippedSources": 0 }` |
| `extension.unload` | `packageName`; optional `retiredJar` | `{ "unloaded": true }` |

- Loading is **lazy and by the app's choice**: the app calls `extension.load` the first time it needs
  a source, not for every installed extension at launch (memory, start-up time).
- Loading an extension already loaded from the same jar returns the existing sources. Loading a
  different jar for the same `packageName` (an update) replaces the old one.
- Only **catalogue** sources (browsable ones) are returned; others are counted in `skippedSources`.
- **Retiring a jar.** When the app removes an extension or replaces it with an update, it unloads
  with `retiredJar`: the path of the jar it is about to delete. The host then, under the same lock
  as `extension.load` and even when nothing is loaded, remembers that jar (by canonical path) as
  retired for the rest of the VM's life: a later `extension.load` of it is refused with
  `extensionInvalid` before any extension code runs, so a load the app handed over before the
  change cannot bring the removed sources back. The extension is unloaded only if it is loaded
  **from that jar**; if another jar of the package is loaded (an update already in use),
  it stays and `unloaded` is `false`. Without `retiredJar` the unload is the plain one: whatever jar
  is loaded is unloaded, and any jar may be loaded again. The app retires a jar only after its
  records no longer name it, and gives every installed version its own file name.
- Calls that are running when their extension is unloaded finish normally. If two loaded extensions
  have a source with the same id, the one loaded last answers, and the other once that one is unloaded.
- `extension.load` runs the extension's constructor, so it can fail with `extensionFailed`.
- APK conversion verifies the APK with Android's signature verifier before translating the DEX.
  The host caches converted jars by the SHA-256 of the APK bytes within the supplied cache directory.
  The app records the APK's signer and the generated jar hash. It sends that hash with
  `extension.load` so the host can check the generated jar before loading classes.
- **Signatures.** `extension.inspect` and `extension.load` read every entry of the jar and check it
  against the jar's signature. An entry whose contents do not match, an entry the signature does not
  cover (added after signing), or more than one signer makes the jar `extensionInvalid`. An unsigned
  jar is not an error: it is described without `signingKey`.
- The host trusts the app: it will open any readable path, and it does not decide which keys are
  trusted. That is the installer's job in Swift: a jar is kept only if `signingKey` equals the key
  the user trusted for its repository and `packageName` and `versionCode` match the index entry it
  was downloaded for. (Repository indexes have no checksum; the signature takes its place.)

### Sources

Every source method takes `sourceId` (a string from `SourceInfo.id`). An ID that is not loaded
gives `sourceNotFound`.

| Method | Extra args | → |
|---|---|---|
| `source.filters` | none | `{ "filters": [Filter] }` (the defaults) |
| `source.popular` | `page` (from 1) | `MangaPage` |
| `source.latest` | `page` | `MangaPage`; `unsupported` if `supportsLatest` is false |
| `source.search` | `page`, `query` (string, may be empty), `filters` (optional `[Filter]`) | `MangaPage` |
| `source.mangaUpdate` | `manga`, `chapters` (optional, default `[]`), `fetchDetails` (default true), `fetchChapters` (default true) | `{ "manga": Manga, "chapters": [Chapter] }` |
| `source.pages` | `chapter` | `{ "pages": [Page] }` |
| `source.pageImage` | `page`, `destination` | `ImageResult` |
| `source.fetchUrl` | `url`, `destination` | `ImageResult` |
| `source.mangaUrl` | `manga` | `{ "url": "https://…" }` (the address to open in a browser) |
| `source.chapterUrl` | `chapter` | `{ "url": "https://…" }` |
| `source.preferences` | none | `{ "preferences": [Preference] }`; `unsupported` if `isConfigurable` is false |
| `source.setPreference` | `key` (string), `value` (boolean, string, or `[string]`) | `{ "accepted": boolean, "preferences": [Preference] }`; `unsupported` if `isConfigurable` is false |

**Details of `source.preferences` and `source.setPreference`.** The host attaches the source's
persistent `SharedPreferences` (`source_<sourceId>`, stored under `<dataDirectory>/shared_prefs/`)
to a fresh `PreferenceScreen`, runs `ConfigurableSource.setupPreferenceScreen`, and returns the
flattened preferences. `source.setPreference` finds the preference with `key` (missing, empty,
unknown, or non-editable `info` keys give `invalidArguments` with `argument: "key"`; a `value` of
the wrong JSON type gives `invalidArguments` with `argument: "value"`), calls its
`OnPreferenceChangeListener` (`callChangeListener`), and only if it returns `true` updates and
persists the value (firing any registered `SharedPreferences.OnSharedPreferenceChangeListener`).
`accepted` reports the listener's answer, and `preferences` carries the screen's resulting state so
listener side effects (such as updated summaries or enabled flags) appear immediately. Saved values
survive across process restarts as long as `host.init` receives the same persistent `dataDirectory`.

**Details of `source.mangaUpdate`.** It mirrors Mihon's lib-1.6 `getMangaUpdate`, which returns details
and chapters together. As attempt one found and Mihon itself does, extensions often leave `url`,
`title` or `thumbnailUrl` blank on the details object, so the host **fills a blank `url`, `title`
or `thumbnailUrl` from the `manga` that was passed in**. The host also calls `HttpSource.prepareNewChapter`
on each returned chapter, because that is an extension hook. The rest of what Mihon's app does after
fetching chapters (the chapter-number recogniser, de-duplicating by `url`, ordering) is **not** done
by the bridge; it is library logic for M8 and M12. *This describes Mihon's behaviour from memory; it is to be
checked against Mihon's source before M8 relies on it.* The returned `manga` is what the
extension returned, so its `memo` is whatever the extension put there (empty if it put nothing); whether
the app should replace a stored `memo` with an empty one is an M8 question to settle against Mihon's
source.

**Details of `source.search`.** Search results can repeat a series (one row per matching chapter on
some sites); the bridge returns what the extension returns, and the app de-duplicates by `url`, as
Mihon does.

### Images: `source.pageImage` and `source.fetchUrl` (D4)

```json
{ "id": "c-9", "method": "source.pageImage",
  "args": { "sourceId": "…", "page": { "index": 3, "url": "…", "imageUrl": "…" },
            "destination": "/…/Caches/pages/ab12cd.part" } }
```
→
```json
{ "path": "/…/Caches/pages/ab12cd.part", "bytes": 214803,
  "contentType": "image/jpeg", "imageUrl": "https://…/3.jpg" }
```

- **The image goes to a file, not through the JSON.** The app names `destination`; the host writes
  to `destination + ".tmp"` (`".1.tmp"` and so on while a cancelled call for the same destination is
  still ending) and renames it on success, creating folders as needed, so a half-written
  file is never mistaken for an image. Bytes inside JSON would need base64 (a third larger) and extra
  string copies in an interpreter that hashes at about 8 MB/s.
- A body over 128 MB is refused as `network` (`kind: "other"`): before reading when the server
  announces its length, otherwise as soon as it passes the limit. No file is left behind.
- The file is fetched **through the extension's own HTTP client** with its headers and interceptors,
  because some sources un-scramble images in an interceptor. This is the page-image decision of
  2026-10-08 (Java first, behind an interface).
- If `page.imageUrl` is missing the host resolves it first (`HttpSource.getImageUrl`). The resolved
  address comes back as `imageUrl` for diagnostics; it is **not** a cache key (below).
- `contentType` is the server's `Content-Type`, omitted if it sent none. The app decodes the file
  itself (ImageIO); the host never decodes images.
- **Cache key.** The Swift cache key is built from the page's **identity**, `sourceId` + chapter
  `url` + page `index`, not from its image URL, because many sources hand out expiring or signed
  image URLs. The key never crosses the bridge; it is computed in Swift so that a future native
  provider can produce the same key without Java ([§7](#7-the-page-image-provider)).
- For `source.fetchUrl` the `imageUrl` in the result is simply the address that was asked for.
- `source.fetchUrl` is the same call for any other URL that must go through the source's client and
  headers, in practice **cover images** (some sites need a `Referer` or cookie). Only `http` and
  `https` are accepted. Whether covers should also move to native fetching later is left open until
  M15's measurements (D4).
- Progress is not reported; the reader shows a spinner. (Mihon's `Page.progress` is not surfaced.)

## 6. Errors

Every failure is an `error` object: `{ "code": "<code>", "message": "<text>", … }`.
`message` is written for developers and logs. **The app writes its own user-facing wording from the
`code`** (Q24: errors must say what went wrong and what to do), so the host never has to guess what
a screen should say.

| `code` | Meaning | Extra fields | Typical app message |
|---|---|---|---|
| `invalidArguments` | A required argument is missing or has the wrong type or value. A bug in the app. | `argument` | (not shown; logged) |
| `unknownMethod` | The method name is not in this contract. | | (not shown; logged) |
| `notInitialized` | `host.init` was not called first. | | (not shown; logged) |
| `contractMismatch` | App and host speak different contract versions. | `app`, `host` | "Update the app" |
| `sourceNotFound` | `sourceId` is not loaded. | `sourceId` | reload the extension |
| `extensionInvalid` | The jar cannot be read (no manifest, no entry class, unreadable manifest), or its contents do not match its signature, or (`extension.load`) its hash changed or the app retired it (§5). Also covers an APK that fails verification or conversion. | | "This extension file is damaged. Reinstall it." |
| `extensionFailed` | The extension's own code threw (constructor, parser, …). Usually the site changed and the extension is out of date. | `exception` (class name), `stack` (optional list of text lines) | "This extension could not read the site. Check for an extension update." |
| `unsupported` | The source does not offer this (for example `latest` on a source without it). | | hide the control |
| `http` | The site answered with an error status. | `status` (and `url` when known; the host does not know it yet) | by status: 403/503 "the site refused or is down", 404 "not found" |
| `network` | No answer: DNS, connection, timeout, TLS. | `kind` (`dns`, `connect`, `timeout`, `tls`, `other`); `url` when known (not yet) | "Check your connection, or the site may be down." |
| `cloudflare` | The site answered with a Cloudflare browser check, and the host could not pass it (no web views, the check timed out or was cancelled, or the site blocks rather than checks). | `status`, `url` | "The site's protection check wasn't passed. Tap Open Website, complete the check there, then try again." |
| `cancelled` | Stopped by `host.cancel`. | | (nothing shown) |
| `timeout` | The bridge call exceeded its deadline. | | "The source took too long to respond. Try again." |
| `internal` | A bug in the host. | `exception`, `stack` | "Something went wrong. Please report it." |

**How `cloudflare` is detected and solved (M10a).** The host's `CloudflareInterceptor` inspects
each response: `cf-mitigated: challenge`, or status 403 or 503 **and** a Cloudflare `Server` header
with a page (HTML) as the answer; a site's own JSON refusal passed through Cloudflare stays `http`.
On such a response it asks the app for a check in a hidden web view (§7.4): the site's old Cloudflare
cookies are deleted first so the solve is fresh, the web view uses WebKit's own Safari User-Agent,
and the check is passed when a new `cf_clearance` cookie appears. If it has not after about 10
seconds and the page is still a check, the app shows it in a sheet so the reader can tap it; after
100 seconds, or on Cancel, it fails. On success the cookies are copied into the host's jar, the
User-Agent is recorded for that site, and the request is sent again with it, over URLSession (the
same network stack as the web view) for requests that may use it. Later requests to the site use
the same User-Agent while the clearance lasts. One check runs at a time; calls that waited reuse its
result, and a site that just failed is not tried again for 15 seconds. Without web views (the
Mac tests, a VM with no app) the call fails with `cloudflare` as before.

How the host decides (so Swift can rely on it): Mihon's `HttpException` becomes `http`;
`UnknownHostException`, `SocketTimeoutException`, `ConnectException`, `SSLException` become
`network`; a call the app stopped becomes `cancelled` (an extension's own time limit does not); any other exception thrown from inside
extension code becomes `extensionFailed`; anything thrown by host code itself becomes `internal`.
With the experimental URLSession transport switched on (M8a, opt-in, see [host/README.md](../host/README.md)) eligible HTTP exchanges through the host's OkHttp client go through URLSession. Its failures are turned into the same exception types first (a timeout into `SocketTimeoutException`, a host not found into `UnknownHostException`, a refused connection into `ConnectException`, a TLS or certificate failure into `SSLException`, anything else into `IOException`), so the codes and kinds above do not depend on the transport. Native network error messages omit URLs and headers. A slow reader can continue using bounded temporary response storage. If that storage fails or exceeds its limit, the bridge reports `network` with `kind: other`, and an incomplete image is discarded. The experimental stage routes unsafe methods, request bodies and incompatible client policies through Java. Early TLS or ATS fallback uses the same Java trust and cleartext policy as the default transport.
The exact exception type also goes into `exception` so a bug report is useful. For `extensionFailed` and `internal`, `stack` lists the failure and each of its causes as `ClassName: message` lines, each followed by its first eight frames (`  at …`), at most 40 lines; it is for logs and diagnosing extensions, never shown to the reader, and the app must not depend on its content. A missing or broken class (`NoClassDefFoundError` and other `LinkageError`s) is `extensionFailed` even when an I/O wrapper carries it, not `network`.

## 7. The Swift side

Nothing in the app other than the files below knows Java exists.

### 7.1 The transport (D7)

```swift
/// Sends one request document and returns one response document.
protocol HostTransport: Sendable {
    func send(_ request: Data) async throws -> Data
}
```
- `JNIHostTransport`: the real one. Calls `shukan_java_call` (see §2.2) on a background queue.
- `ReplayHostTransport`: serves recorded responses from the shared fixture files. Used by the tests
  that cannot start the VM (the VM is built for the iPhone SDK only, so it cannot run in the
  Simulator or in a Mac unit test).

### 7.2 `ExtensionService`

An `actor` that owns the request-ID counter and turns the methods above into typed `async throws`
functions. It does **not** serialise calls: the actor only guards its own counter, and calls run
concurrently. Swift `Task` cancellation sends `host.cancel`.

```swift
actor ExtensionService {
    init(transport: any HostTransport)
    func start(dataDirectory: URL, persistentDirectory: URL? = nil) async throws -> HostInfo
    func cookies(for url: URL) async throws -> [HostCookie]
    func setCookies(_ cookies: [HostCookie], userAgent: String? = nil) async throws -> Int  // stored count
    func clearCookies() async throws

    func inspect(jar: URL) async throws -> ExtensionInfo
    func load(jar: URL) async throws -> LoadedExtension     // ExtensionInfo + [SourceInfo]
    func unload(packageName: String) async throws

    func filters(_ source: SourceID) async throws -> [Filter]
    func popular(_ source: SourceID, page: Int) async throws -> MangaPage
    func latest(_ source: SourceID, page: Int) async throws -> MangaPage
    func search(_ source: SourceID, page: Int, query: String, filters: [Filter]) async throws -> MangaPage
    func mangaUpdate(_ source: SourceID, manga: Manga, chapters: [Chapter],
                     fetchDetails: Bool, fetchChapters: Bool) async throws -> MangaUpdate
    func pages(_ source: SourceID, chapter: Chapter) async throws -> [Page]
    func webURL(_ source: SourceID, manga: Manga) async throws -> URL
    func webURL(_ source: SourceID, chapter: Chapter) async throws -> URL
    func fetchFile(_ source: SourceID, url: URL, to destination: URL) async throws -> FetchedFile
    func preferences(_ source: SourceID) async throws -> [SourcePreference]
    func setPreference(_ source: SourceID, key: String, value: PreferenceValue) async throws -> PreferenceUpdate
}
```

Types (`Manga`, `Chapter`, `Page`, `Filter`, `SourceInfo`, …) are plain `Codable` structs and enums that
mirror §4 field for field, **including `memo` as an opaque `JSONValue`** that is decoded and
encoded without interpretation.

Failures are one error type:

```swift
enum ExtensionServiceError: Error {
    case host(HostError)        // an `error` response: code + message + extra fields
    case transport(Error)       // the VM or the call could not be reached
    case decoding(Error)        // the host answered something this contract does not describe
    case cancelled
}
```

### 7.3 The page image provider (D4)

The reader, the image cache and the downloader depend on this protocol only, never on
`ExtensionService` or Java (decision of 2026-10-08):

```swift
struct PageRef: Hashable, Sendable {      // the identity of one page
    let source: SourceID
    let chapterURL: String
    let page: Page                         // as returned by `pages`, unchanged
    var cacheKey: String { /* source + chapter URL + page.index, hashed */ }
}

struct PageImage: Sendable {
    let file: URL            // already on disk, in the cache location the caller asked for
    let contentType: String?
    let cacheKey: String
}

protocol PageImageProvider: Sendable {
    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage
}

struct JavaPageImageProvider: PageImageProvider { /* calls source.pageImage */ }
```

A native provider added later implements the same protocol for a chosen source and writes the same
kind of file under the same `cacheKey`. M3 builds `JavaPageImageProvider` only.

### 7.4 Web views: the second channel (M10a)

Cloudflare checks and extensions' `android.webkit.WebView`s need the host to call the app. This is a
message queue next to `Bridge.call`, not part of it: the host sends JSON messages with
`Natives.webSend` and reads the app's with `Natives.webNextEvent`; the app installs a handler with
`shukan_web_install` and answers with `shukan_web_post` (`app/Shukan/Natives/ShukanWeb.h`). Each
message has a `target` (one solve or one web view). Without an installed handler `webAvailable` is
false and nothing is sent.

| Host → app (`op`) | App → host (`type`) |
|---|---|
| `cf.solve` {`url`, `cookies`, `hiddenMs`, `timeoutMs`}, `cf.cancel` | `cf.done` {`ok`, `reason`?, `userAgent`?, `cookies`?, `interactive`} |
| `view.create`, `view.settings` {`userAgent`?, `javaScript`, `blockNetworkLoads`}, `view.load` {`url`, `headers`?, `cookies`}, `view.loadData` {`baseUrl`?, `data`, `mimeType`, `encoding`, `cookies`}, `view.eval` {`callback`, `script`}, `view.addInterface` {`name`, `methods`}, `view.removeInterface`, `view.decide` {`request`, `allow`}, `view.stop`, `view.reload`, `view.goBack`, `view.goForward`, `view.destroy` | `view.pageStarted`, `view.pageFinished` {`url`, `title`?, `cookies`}, `view.cookies` {`cookies`}, `view.progress`, `view.error` {`url`, `code`, `description`, `mainFrame`}, `view.httpError`, `view.evalResult` {`callback`, `value`}, `view.jsCall` {`name`, `method`, `args`}, `view.console`, `view.shouldOverride` {`request`, `url`, `mainFrame`, `redirect`, `gesture`, `method`} |

The host's `android.webkit.WebView` runs its clients' callbacks on its main thread (the one behind
`Handler` and `Dispatchers.Main`) and JavaScript interface calls on a `JavaBridge` thread, as
Android does. Cookies go to the web view with each load and come back with each finished load and
whenever the page changes them. Known limits: WebKit cannot hand a page's requests to Java, so
`shouldInterceptRequest` is never called; a JavaScript interface method's return value does not
reach the page (calls are one-way); and an `Activity` is not provided.

## 8. How it is tested

The point of the contract is that **both ends are checked against the same documents.**

### 8.1 Shared fixtures

`docs/bridge-fixtures/` holds pairs of files: `NN-name.request.json` and `NN-name.response.json`,
one pair per method and one per error code. They are written by hand from this document, then
become the reference.

- **Kotlin side:** a test runner sends every request to the real `Bridge.call` and checks that the
  response has the same shape and values as the fixture (ignoring `id` and `elapsedMs`).
- **Swift side:** `ReplayHostTransport` serves the fixture responses. The tests check that
  `ExtensionService` decodes them to the expected Swift values **and** that the request it encodes
  matches the request fixture (compared as JSON, not as text).

If either end drifts from the contract, one of the two suites fails.

**Comparison rules** (the same on both sides; also written in `docs/bridge-fixtures/README.md`):
`${BASE}`, `${JAR}`, `${DATA}` and `${DEST}` in a fixture stand for the run's test-server address,
test-extension jar, data folder and image folder. `elapsedMs` is ignored; so are the `message` and
`exception` and `stack` texts of an error (the code and the other fields count) and the `java` version in the
`host.init` answer.

**Fixtures are reviewed, not just recorded.** The requests are written by hand; the first answers are
recorded from the host with `contract-tests.sh --record` and then read line by line against this
document before they become the reference. (M3b's review found nothing wrong in the 39 answers but did
find a missing field in this document, `sourceId` on `sourceNotFound`, now added.)

### 8.2 A test extension that touches no outside site (D7)

To exercise every method, filter type, `memo` round trip and error code deterministically, the repo
gets a small **test extension** (a jar built in `host/` test sources) that talks to a local HTTP
server inside the test, using the JDK's own built-in server. No new library, no outside host, no
flakiness. It is also what makes the error cases testable (it can answer 503, hang, or cut the
connection on demand).

### 8.3 Real extensions

"A handful of extensions" from the plan: the live ones, run through the same `Bridge.call` path.
The one already known to work plus a few chosen to cover the different shapes. The
**list, with the reason for each, is proposed before anything is run**, and uses `SAFE` extensions from
a repository index so as not to hit adult sites for a regression test:

- an HTML-parsing source (`ParsedHttpSource`),
- a JSON-API source,
- a source with several filter types,
- a source whose pages need the second request for `imageUrl`,
- one that un-scrambles images in an interceptor (to prove `pageImage` goes through the client).

These need the network and are therefore **opt-in** (a script, not part of the always-on tests).

### 8.4 Which VM runs what

| Check | Where |
|---|---|
| Kotlin fixtures + test extension | Mac, on HotSpot **and** on the OpenJ9 build (the host already runs on both) |
| Swift decoding/encoding against fixtures | Mac or Simulator, `ReplayHostTransport` |
| Real VM + Swift + glue + a real extension | **a physical iPhone**: the existing diagnostic screen runs `inspect → popular → mangaUpdate → pages → pageImage` for an installed extension (the app bundles none) through `ExtensionService` and prints the results. A diagnostic screen only, no real UI |

## 9. The compatibility sweep

`tools/sweep` runs every `SAFE` extension of a repository index (a local copy in `build/`) through the bridge: `extension.load`,
then `popular`, then `mangaUpdate` on the first title, then `pages` on its first chapter, then
`pageImage` for page 0. It records a verdict per extension and per step (`ok`, or the error code)
as a `.tsv` file in `build/sweep-results/` (not in git), so changes can be compared with earlier runs. It
**goes through `Bridge.call`**, the same document path the app uses, which is exactly what attempt
one's sweeps did not do.

Because this contacts hundreds of third-party sites, it is run first on a sample of ~10 and the
output reviewed; the full set runs only after that review approves it. It goes one request at a time
per site and must not hammer any of them.

## 10. Decisions

| # | Decision | Recommendation | Cost of the alternative |
|---|---|---|---|
| **D1** | One JSON request string in, one JSON response string out, with `id` and `elapsedMs` ([§2.1](#21-one-call-one-json-string-in-one-json-string-out-d1)) | Yes | `call(method, args)` is slightly simpler to type but a call is no longer a self-contained document for fixtures and logs |
| **D2** | Calls may overlap; worker pool of 4; `host.cancel`. This rewrites the C glue ([§2.2](#22-concurrency-and-cancelling-d2)). **Approved 2026-10-09, done in M3c.** | Yes. The reader's preloading needs it, and doing it later means re-testing the VM start-up | Keep one-at-a-time and fix it in M9, when the reader is the one asking |
| **D3** | Source IDs as strings; enums as strings; dates in milliseconds ([§3](#3-json-conventions)) | Yes | Numbers for IDs break in any JavaScript or `jq` tool and in Swift if anyone uses `Int` by mistake |
| **D4** | Images go to a file, not through JSON; cache key built in Swift from page identity; covers also go through `source.fetchUrl` (Java) for now ([§5](#images-sourcepageimage-and-sourcefetchurl-d4)) | Yes | Bytes through JSON cost a third more memory and copies. Native cover loading can still be added later without changing this contract |
| **D5** | Structured error codes; the app writes the user wording ([§6](#6-errors)) | Yes | Plain messages: simpler, but the app cannot tell "site down" from "extension out of date" |
| **D6** | Version 1 covers what M3-M10 need; settings, URLSession and WebView are reserved with no promised shape ([§1](#reserved-not-part-of-contract-version-1)). **Cloudflare:** detection (`cloudflare` error) is in v1; solving waits for the **M10a** spike. **Approved 2026-10-09** for the Cloudflare part. | Yes | Specifying them now means guessing |
| **D7** | Tests: shared fixtures; a test extension on the JDK's built-in HTTP server; `ReplayHostTransport` on the Swift side; the real VM only on the iPhone ([§8](#8-how-it-is-tested)). Kotlin tests use a plain runner like the host's `main`, no new dependency. **Approved 2026-10-09 (the plain runner).** | Plain runner, no new dependency | JUnit gives nicer reports and IDE integration but is a new library (rule 6) |
| **D8** | Sweep: SAFE extensions only, via `Bridge.call`, sample of ~10 first, full run only after the sample is reviewed and approved ([§9](#9-the-compatibility-sweep)) | Yes | |
| **D9** | M3 is split into four check-ins: **M3a** this contract; **M3b** the Kotlin side and its tests on the Mac; **M3c** the C glue and the Swift `ExtensionService`, provider and replay tests, then the full chain on the iPhone; **M3d** the opt-in real-extension tests and the sweep. **Approved 2026-10-09.** | Yes (the milestone rule: split, never stretch) | One big M3 with one check-in at the end |

## 11. Change history

| Version | Date | Change |
|---|---|---|
| 1 (draft 1) | 2026-10-09 | First draft, for approval. |
| 1 (approved) | 2026-10-09 | Approved with all recommendations (D1-D9). Same day, before approval: `cloudflare` detection moved into v1, solving left to the M10a spike; D2, D7 (plain runner) and D9 answered. |
| 1 (M3b clarifications) | 2026-10-09 | No change to what the app sends or receives except the additions noted here. Cancelling made real (§2.2); extension code runs on the host's own 16 MB-stack threads, so the glue's workers only wait (§2.2); `sourceId` on `sourceNotFound`; `url` on `http` and `network` errors is "when known" (§6); notes on `memo` in `mangaUpdate` and on `fetchUrl`'s `imageUrl` (§5); comparison rules and review of the fixtures (§8.1). |
| 1 (M3c clarifications) | 2026-10-12 | No change to what the app sends or receives. `Bridge.callUtf8` added as the byte-based entry point for the native transport (§2.1). The C glue now has the worker pool and `host.cancel` worker described in §2.2 (four general workers, one control worker, response allocated by the glue). |
| 1 (M3d clarification) | 2026-10-12 | Additive only: optional `stack` field on `extensionFailed` and `internal` errors (§6); a missing or broken class is `extensionFailed` rather than `network`. Found by the compatibility sweep, where 100+ calls failed as `network` because of a missing class. |
| 1 (M6 addition) | 2026-10-12 | Additive only: optional `versionCode` and `signingKey` on `ExtensionInfo` (§4); `extension.inspect` and `extension.load` check the jar's signature, and a jar that does not match it is `extensionInvalid` (§5, §6). The sentence about checking a repository checksum is replaced: indexes have none, and the installer compares `signingKey` with the repository's key instead. Fixtures 39-41 (unsigned, altered, entry added after signing); the test extension is now signed with a test-only key. |
| 1 (M7 addition) | 2026-12-10 | Additive only: optional `retiredJar` on `extension.unload` (§5). Retires that jar for the VM's life (a later `extension.load` of it is `extensionInvalid`) and unloads the extension only if it is loaded from that jar. Without it, `extension.unload` is unchanged, and the app leaves the key out rather than sending `null`. Fixtures unchanged; the cases are extra checks in the contract runner. Closes a race where a load handed over before an update or removal published the sources of an extension the installer had already removed. |
| 1 (M8a clarification) | 2026-12-10 | No change to what the app sends or receives. The host's OkHttp client can send its HTTP exchanges through URLSession (experimental and opt-in; Java's sockets remain the default), so "URLSession as the network transport" leaves the reserved list (§1): it needed no Java → Swift channel, only native methods the host calls. URLSession failures map onto the existing `network` kinds (§6); The URLSession path checks `host.cancel` while waiting for the head, reading the body, or holding the body unread, approximately every 50 ms (§2.2). The fixtures pass unchanged over both transports (the contract runner runs them twice). |
| 1 (M10c addition) | 2026-12-11 | Additive only: `Preference` shared type (§4) and `source.preferences` / `source.setPreference` methods (§5), removing per-extension settings from the reserved list (§1). Host `SharedPreferences` are now persisted under `<dataDirectory>/shared_prefs/` across launches. |
| 1 (M10a addition) | 2026-12-11 | Additive only: optional `persistentDirectory` on `host.init`; `cookies.get`, `cookies.set` and `cookies.clear` (§5); the host now solves Cloudflare checks in a hidden web view and fails with `cloudflare` only when that does not work (§6); a second channel for web views next to `Bridge.call` (§7.4), which takes Cloudflare solving and `WebView` off the reserved list (§1). Fixtures unchanged; the new methods are covered by the host's web tests and the app's device checks. |
