# host: the Kotlin extension host

Loads a Mihon extension from its jar and asks it for things (popular titles, search,
chapters, pages). It runs inside the Java 17 VM that is linked into the app (`../runtime`),
and on the Mac for development. Java is only an extension sandbox; everything else in
Shūkan is Swift.

What it provides to extensions, which are compiled against the Mihon app and Android:

- the Mihon extension API (`eu.kanade.tachiyomi.source.*`, `network.*`), copied from
  Suwayomi-Server (see `NOTICE.md`)
- a small set of Android classes with Android's signatures (`Context`, `Application`,
  `SharedPreferences`, `Uri`, `androidx.preference`, ...), written for this project
- the services extensions look up through Injekt: `Application`, `NetworkHelper`, `Json`
  (`HostEnvironment`)

## Try it on the Mac

```bash
cd host
gradle installDist
gradle nativeLibrary     # only for extensions that use images, text or JavaScript (see below)
java -Dshukan.natives=build/natives/libshukannatives.dylib \
  -cp "build/install/shukan-host/lib/*" shukan.host.MainKt popular path/to/extension.jar
```

prints the first page of the extension's popular titles as JSON. It contacts the
extension's own site. `runtime/55-stage-host.sh` puts the host's jars into the app bundle. Extension jars are listed in a repository's `index.json` under
`extensionList.extensions[].resources.jarUrl`.

## The bridge and its tests

`Bridge.call(requestJson)` is the one door, specified in `../docs/bridge-contract.md`; the code is
in `src/main/kotlin/shukan/host/bridge/`. The app reaches it through `Bridge.callUtf8` (bytes in,
bytes out) from `app/Shukan/ShukanJava.c`. `Bridge.popular` is now only the Mac command line tool
shown under "Try it on the Mac"; the app no longer uses it.

```bash
./contract-tests.sh            # contract tests on the Java Gradle finds (HotSpot)
./contract-tests.sh openj9     # the same on the OpenJ9 build, the VM the app carries
./contract-tests.sh --record   # write answers into ../docs/bridge-fixtures (then review them)
./sweep-tests.sh openj9        # the parallel compatibility sweep's pacing and coordinator, offline
```

The tests need no outside site and no test library: a small extension (`src/testExtension/`, built
into its own jar) talks to a server on 127.0.0.1 (`src/test/.../TestServer.kt`), and the runner
(`Runner.kt`) sends every fixture in `../docs/bridge-fixtures` through `Bridge.call`, then does a few
checks that do not fit one request and one answer (overlapping calls, cancelling, files left on disk).
The test extension jar is signed with a test-only key (`src/testExtension/README.md`); the runner
writes unsigned, altered and extra-entry copies of it for the signature fixtures, and, if this
checkout has the real jars kept from M3d in `../build/extensions/`, inspects every one of them too
(offline).

`extension.inspect` and `extension.load` read the whole jar and check every entry against its
signature (`ExtensionLoader.readInfo`): an altered entry, an entry the signature does not cover, or
two signers make the jar invalid. An unsigned jar is reported without a `signingKey`; refusing it is
the app's decision.

## The network transport (URLSession)

**Experimental, off by default everywhere, the app included.** When it is switched on, the host's
OkHttp client (`NetworkHelper.client`, including eligible clients derived with `newBuilder()`)
can send supported HTTP exchanges through iOS `URLSession`. It is on only when the VM is started
with `-Dshukan.httpTransport=urlsession`: a Debug build of the app does that with the launch argument
`--http-transport urlsession` (`app/Shukan/Diagnostics/DebugLaunch.swift`, for example
`xcrun simctl launch <device> com.shukanreader.app --http-transport urlsession`, or the same arguments
in an agent-device launch), and the diagnostics screen's VM report then says `http transport:
urlsession (experimental)`. Release builds, plain Debug launches, the Mac command line and the Mac
sweep keep Java's sockets and TLS. A controlled comparison on a physical iPad verified both
transports. Any default change requires separate maintainer approval.

URLSession is an HTTP transport, not a socket, so it cannot sit under OkHttp as a socket factory.
OkHttp 5.5.0 runs each call through one interceptor list: the client's interceptors, then its own
`RetryAndFollowUpInterceptor` (redirects, retries, authenticators), `BridgeInterceptor` (cookie jar,
default headers, gzip), `CacheInterceptor`, `ConnectInterceptor` (Java sockets and TLS), the network
interceptors and `CallServerInterceptor`. `shukan.host.network.UrlSessionRouting`, the client's first
interceptor, retains OkHttp's application interceptors and follow-up machinery, with the
URLSession transport differences listed below. Initial bypasses, including clients with extension-supplied network
interceptors that may use `chain.connection()`, use the original OkHttp chain. The host-owned
page-image progress interceptor wraps the body at either exchange boundary and needs no connection. For eligible calls,
the rebuilt chain runs `UrlSessionStage` before `ConnectInterceptor`. An exchange ruled out at
that stage, or retried over Java, continues through OkHttp's connection and server interceptors
in the rebuilt chain with the effective chain settings. The native half is
`app/Shukan/Natives/ShukanHTTP.m` (built into the app, and into the Mac
dylib so the tests run it): no redirect followed natively, no native cookies, cache or credentials,
the system's default trust, nothing logged.

| Case | What happens |
|---|---|
| A `GET`, `HEAD` or `OPTIONS` URLSession refuses without a response and with zero reported body bytes sent: TLS handshake or certificate evaluation (`-1200`…`-1204`) or App Transport Security (`-1022`, plain `http://`) | Sent again by Java's TLS with Java's default trust, and that host stays on Java for the rest of the process (256 hosts at most). Never once a response arrived or a body byte left. |
| Any other method (`POST`, `PUT`, `PATCH`, `DELETE`, …), or any request body | Goes directly through Java with the original request and normal OkHttp retry and follow-up policy. The native stage has no way to establish whether a failed write reached the server. |
| Headers URLSession reserves (`Authorization`, `Proxy-Authorization`, ...), `Upgrade`, `Expect`, custom framing or connection fields, a `Host` that differs from the URL, any request field repeated (two `Cookie` lines: URLSession would join them with commas) | Sent by Java, so the headers arrive as set. |
| An `Accept-Encoding` set by the caller or any application interceptor (OkHttp then hands back the encoded bytes), or none at all after `BridgeInterceptor` (a `Range` request; URLSession would add its own) | Sent by Java. |
| WebSocket calls; clients with extension-supplied network interceptors (except to a site with a Cloudflare clearance, where they run just before the URLSession exchange), or with their own DNS, proxy, socket factory, TLS settings, certificate pins, authenticators, connect timeouts, connection specs or protocols | Sent by Java, through OkHttp's unchanged chain. |
| An interceptor that changes those settings on the chain itself (`chain.withCertificatePinner`, `withDns`, `withProxy`, `withSslSocketFactory`, `withHostnameVerifier`, ...) | Checked again just before sending: that exchange is sent by Java with the settings as changed. |
| An effective system HTTP proxy or a proxy auto-configuration result | Sent by Java before starting a native task. URLSession can still observe network changes after the check. |
| Clients an extension builds from scratch (`OkHttpClient()`), and other transports (`HttpURLConnection`, ...) | Never pass the routing interceptor: Java, as before. |
| Compressed responses | URLSession decodes gzip, deflate and Brotli itself and keeps the headers; the stage removes `Content-Encoding` and `Content-Length`, as `BridgeInterceptor` does after decoding. Native image progress counts decoded bytes and the total length may be unknown. |
| Repeated response headers | URLSession joins them with `, `; `Set-Cookie` is split at likely cookie boundaries outside quoted values. Foundation does not expose the original field boundaries. Header-name case may differ (OkHttp compares names without case). |
| Cancelling (`Call.cancel`, `host.cancel`) | Checked approximately every 50 ms while waiting for the head, reading the body, or holding a body open without reading it (a watcher thread checks open bodies); the native task is cancelled and freed, and a later read fails as `Canceled`. |
| Timeouts | The chain's read timeout is URLSession's idle timeout and can also affect connecting. A whole-call deadline captured at routing entry is enforced through response body completion, close, or cancellation (`InterruptedIOException: timeout`). A timed call with application interceptors ahead of routing uses the original Java chain. Changes made to the call's timeout after routing are outside the experimental deadline. |
| Response storage | Up to 1 MiB of queued body data per exchange, plus the current URLSession delivery and buffers owned by the system or caller. Excess arrivals are written to an unlinked temporary file, up to 128 MiB per exchange and 256 MiB across the process. Limits count the full file until it drains. Quota and local I/O failures terminate the exchange explicitly. EOF, close, cancellation, deadline expiry and Cleaner cleanup release any remaining file. |

The shared URLSession delegate queue never waits for Java to read. Waiting on that queue stalled other
requests in the original experiment, and suspending a URLSession data task did not reliably backpressure
deliveries after resuming it on macOS. A download task would put the whole response on disk before exposing
its body, removing streaming and paying for disk I/O on every response. The bounded spill keeps the
streaming interface, uses disk only when the consumer falls behind, and lets a slow reader drain a complete
response within the disk limits. File I/O runs on the shared queue, so slow storage can still delay
other callbacks. The bounds cover the transport's owned backlog, not process footprint, system buffers,
filesystem allocation overhead, or caller buffers. Normal response destination files are separate.

Over URLSession, protocol is reported as HTTP/1.1 (the connection may use HTTP/2 or HTTP/3), the message
is the standard reason phrase, and the OkHttp handshake and connection events are unavailable. Repeated
response fields may be joined, names may change case, and Apple and Java use different trust stores.
The optional fallback applies Java's existing trust and cleartext rules. Redirects remain with OkHttp,
including cookie updates before the next hop. The routing
uses OkHttp's internal classes and is compiled against the pinned 5.5.0, so an OkHttp update has to
check `UrlSessionRouting` again. `./contract-tests.sh` runs the fixtures over both transports and then
the transport's own tests (`src/test/kotlin/shukan/host/transport`, servers on 127.0.0.1 only).

## Images, text and JavaScript (the native backend)

Some extensions cut scrambled page images apart and put them together again, draw text into an image
(comic sites' alt-text pages), or run a site's JavaScript. The host provides `android.graphics`
(`Bitmap`, `BitmapFactory`, `Canvas`, `Paint`, `Rect`, `RectF`, `Color`, `Typeface`), `android.text`
(`StaticLayout`, `TextPaint`, `Layout`, `Html`, `Spanned`, `SpannableString`, the `android.text.style`
span bases) and `app.cash.quickjs.QuickJs` for them. Layout and drawing use a spanned text's characters
only; CoreText's own font fallback covers characters the paint's font lacks (`Paint.hasGlyph` counts
fallback fonts, as Android's does).

- **Pixels and drawing are Java.** A `Bitmap` is an int array of Android colour ints; `Canvas`
  (transform, clip, `drawBitmap`, `drawColor`, `drawRect`) works on it in Java, sampling each
  destination pixel's centre as Skia does. A draw with no scaling or rotation and whole-pixel offsets
  is a row-by-row copy, so descrambled pages are exact, pixel for pixel, on every VM.
- **Decoding, encoding, text and JavaScript are native**: `shukan.host.natives.Natives`, with the C
  side in `../app/Shukan/Natives/` (ImageIO and CoreGraphics, CoreText, JavaScriptCore). The app
  builds those files in and registers the methods when the VM starts (`ShukanJava.c`); on the Mac
  the same files are built into `build/natives/libshukannatives.dylib` (task `nativeLibrary`), which
  the scripts pass as `-Dshukan.natives=<path>`. So the Mac tests run the phone's code, not a
  stand-in. Without it these classes throw `UnsatisfiedLinkError`.
- Differences from Android: iOS has no WebP encoder, so `compress(WEBP)` and `WEBP_LOSSLESS` write
  PNG and `WEBP_LOSSY` writes JPEG (decoders go by the bytes, not the name); fonts are Apple's
  ("sans-serif" is the system font), so text measures a little differently; a filtering paint scales
  bilinearly but not with Skia's exact weights; QuickJs errors carry JavaScriptCore's messages, and
  `compile`/`execute` and the Java-interface bindings are not provided.

```bash
./shim-tests.sh            # tests of these classes (descrambling pixel for pixel, PNG/JPEG, text, QuickJs)
./shim-tests.sh openj9     # the same on the OpenJ9 build
```

## Cloudflare, cookies and WebView (M10a)

`src/main/kotlin/shukan/host/web/` holds the host's side of the second channel to the app
(`../docs/bridge-contract.md` §7.4): `CloudflareSolver` asks the app to pass a Cloudflare check in a
hidden web view, `CloudflareInterceptor` uses it and keeps the User-Agent each clearance was issued
for (`Clearances`), and `android.webkit.WebView` (`src/main/java/android/webkit/`) drives one of the
app's web views per instance. `HostCookies` is the one cookie jar (OkHttp's and `CookieManager`'s),
saved to `cookies.json` in the folder `host.init` names as `persistentDirectory`. Requests to a site
with a clearance go through URLSession, the web view's network stack, even when the experimental
transport is off. `org.json` and a main dispatcher for `Dispatchers.Main` (the thread behind
`Handler`) are provided too.

`./contract-tests.sh` ends with these classes' tests (`src/test/kotlin/shukan/host/web/WebTests.kt`),
which run against a stand-in for the app's web views and a server on 127.0.0.1. The real WebKit side
is checked in the app: in a Debug build in the Simulator, start the fixture site the checks name, then
launch with `--sweep <file> --runner shukan/host/web/WebDeviceChecksKt --classpath
host/build/classes/kotlin/test` (the file holds the site's address; see `WebDeviceChecks.kt`).
Without the app (on the Mac) there are no web views: a check fails with `cloudflare` and a `WebView`
reports an error for every load.

Limits: `shouldInterceptRequest` is never called (WebKit does not hand a page's requests to Java),
JavaScript interface methods cannot return values to the page, and there is no `Activity`.

## Not done yet

- zstd responses are not supported: `okhttp-zstd` needs a native library with no iOS build,
  so it is left out and `okhttp3/zstd/Zstd.kt` stands in for it, advertising an encoding no
  server uses. gzip and Brotli work.
