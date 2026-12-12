# host: the Kotlin extension host

Loads Mihon extension jars and executes source calls inside the embedded Java 17 VM (`../runtime`) or on macOS for development. Provides:
- Mihon extension API (`eu.kanade.tachiyomi.source.*`, `network.*`), from Suwayomi-Server (see `NOTICE.md`).
- Android shims (`Context`, `Application`, `SharedPreferences`, `Uri`, `androidx.preference`, `android.graphics`, `android.text`, `android.webkit`, `org.json`, `Dispatchers.Main`).
- Injekt services: `Application`, `NetworkHelper`, `Json` (`HostEnvironment`).

## Commands

```bash
cd host
export JAVA_HOME=/opt/homebrew/opt/openjdk@21
./gradlew printContractTestPaths     # once online on a fresh checkout to populate Gradle cache
./contract-tests.sh /opt/homebrew/opt/openjdk@21/bin/java
./contract-tests.sh openj9           # same suite on embedded OpenJ9
./contract-tests.sh --record         # record fixtures into ../docs/bridge-fixtures (review diff!)
./shim-tests.sh openj9               # graphics/text/QuickJs native shim tests
./sweep-tests.sh openj9              # offline parallel sweep tests
```

After changing `host/`, run `../runtime/55-stage-host.sh` to restage jars into `build/ios-runtime/host/`.

Mac CLI check (contacts the extension's site):
```bash
gradle installDist nativeLibrary
java -Dshukan.natives=build/natives/libshukannatives.dylib \
  -cp "build/install/shukan-host/lib/*" shukan.host.MainKt popular path/to/extension.jar
```

## Bridge & Signatures

- Entry point: `Bridge.call(requestJson)` / `Bridge.callUtf8` (`src/main/kotlin/shukan/host/bridge/`), specified in `../docs/bridge-contract.md`.
- Offline tests use `src/testExtension/` (test-signed jar) + loopback `TestServer.kt` + `../docs/bridge-fixtures/`.
- `extension.inspect` / `extension.load` verify every jar entry against its signature (`ExtensionLoader.readInfo`); altered, uncovered, or multi-signer jars fail. Unsigned jars omit `signingKey` (app decides whether to reject).

## Native Backend (Images, Text, JavaScript)

`shukan.host.natives.Natives` backs `android.graphics`, `android.text`, and `app.cash.quickjs.QuickJs`:
- **Drawing is Java:** `Bitmap` is an int array; `Canvas` runs in Java (exact pixel-for-pixel descrambling).
- **Decode/encode/text/JS are native:** `../app/Shukan/Natives/` (ImageIO, CoreGraphics, CoreText, JavaScriptCore), compiled into the app and into `build/natives/libshukannatives.dylib` on macOS.
- **Android diffs:** No iOS WebP encoder (`WEBP`/`WEBP_LOSSLESS` → PNG, `WEBP_LOSSY` → JPEG); Apple system fonts; bilinear scaling weights differ slightly from Skia; QuickJs lacks `compile`/`execute` and Java-interface bindings.

## Cloudflare, Cookies & WebView

`src/main/kotlin/shukan/host/web/` implements the second bridge channel (`../docs/bridge-contract.md` §7.4):
- `CloudflareSolver` / `CloudflareInterceptor` / `Clearances` solve challenges in a hidden `WKWebView` (sheet if tap needed) and route cleared hosts through URLSession.
- `HostCookies` unifies OkHttp + `CookieManager`, persisted to `<persistentDirectory>/cookies.json`.
- Limits: `shouldInterceptRequest` is never called; JS interface methods cannot return values; no `Activity`; no web views on Mac CLI.

## Experimental URLSession Transport

**Off by default** (Java sockets/TLS are default; opt-in via `-Dshukan.httpTransport=urlsession` or Debug `--http-transport urlsession`).
- `shukan.host.network.UrlSessionRouting` + `UrlSessionStage` (pinned to OkHttp 5.5.0 internals) routes eligible `GET`/`HEAD`/`OPTIONS` calls through `app/Shukan/Natives/ShukanHTTP.m`, keeping OkHttp application interceptors, redirects, and cookies.
- Automatically falls back to Java for non-idempotent/body requests, reserved/repeated/custom `Accept-Encoding` headers, WebSockets, proxies, custom DNS/TLS/network interceptors, and pre-response TLS/ATS failures (host pinned to Java for process lifetime).
- Streams responses with bounded spill (1 MiB RAM, 128 MiB/exchange, 256 MiB/process temp file); cancellation polled ~50 ms; whole-call deadline enforced.

## Known Gaps

- `zstd` responses are unsupported (`okhttp3/zstd/Zstd.kt` stub); gzip and Brotli work.
