<!-- Status: Tracked (public, contributor-facing). -->

# Build, Test & Verification Guide

Run checks in order and stop at the first failure. Commands assume the repository root as working directory.

## 1. Core Test Suite

```bash
# a) Swift packages (fast, offline, no Java)
(cd app/Packages/ShukanBridge && swift test)
(cd app/Packages/ShukanExtensions && swift test)

# b) Kotlin host contract tests (offline; name JDK 21 explicitly). Each run does four passes: the
#    fixtures over Java's sockets, the same fixtures over the experimental URLSession transport, the
#    transport's own tests, and the Cloudflare solver, cookie jar and WebView tests against a stand-in
#    for the app's web views (servers on 127.0.0.1 only). In the app URLSession is opt-in: launch a
#    Debug build with `--http-transport urlsession` (DebugLaunch.swift) to try it.
(cd host && JAVA_HOME=/opt/homebrew/opt/openjdk@21 ./contract-tests.sh /opt/homebrew/opt/openjdk@21/bin/java)

# c) Kotlin host contract tests on our embedded OpenJ9 build (needs runtime/ built)
(cd host && ./contract-tests.sh openj9)

# d) Restage host jars into build/ios-runtime/host/ after any host/ change
#    (the app build stops with an error while the staged jars are older than host/)
runtime/55-stage-host.sh

# d2) Fetch the pinned bundled extension files (once; Release builds require them)
runtime/60-fetch-bundled-extensions.sh

# e) iOS Simulator build (Apple Silicon; links the real OpenJ9 Simulator runtime)
(cd app && xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build)
```

For iPad layout checks, substitute `-destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)'`.

## 2. Simulator CLI & Debug Launch Arguments

Debug builds accept launch arguments (`app/Shukan/Diagnostics/DebugLaunch.swift`); Release builds ignore them.

```bash
APP=<DerivedData>/Build/Products/Debug-iphonesimulator/Shukan.app
xcrun simctl boot 'iPhone 18 Pro'
xcrun simctl install booted "$APP"

# Run bridge diagnostics against an installed extension or a local jar
xcrun simctl launch --console-pty booted com.shukanreader.app \
  --open diagnostics --extension /path/to/extension.jar

# Open Extensions screen and exercise install / update / remove / mark-outdated
xcrun simctl launch booted com.shukanreader.app --open extensions --install <packageName>

# WebView and Cloudflare checks against the app's real WebKit views (M10a): start the local site,
# then run the checks (the file holds the site's address; build the host's test classes first with
# `(cd host && ./gradlew testClasses)` and restage the host)
~/.local/bin/python3 -I tools/web-fixture.py 18775 &
echo http://127.0.0.1:18775 > /tmp/web-checks.txt
xcrun simctl launch --console-pty booted com.shukanreader.app --sweep /tmp/web-checks.txt \
  --runner shukan/host/web/WebDeviceChecksKt --classpath "$PWD/host/build/classes/kotlin/test"

# Capture a Simulator screenshot
xcrun simctl io booted screenshot /tmp/shukan-sim.png
```

Debug builds also allow `http://127.0.0.1` repository URLs so a local index and jars can be served with `~/.local/bin/python3 -m http.server`.

## 3. Compatibility Sweep

```bash
# Run on Mac (OpenJ9) — sample of 10 or all SAFE extensions
tools/sweep.sh sample 10
tools/sweep.sh all

# Run inside the iOS Simulator's embedded OpenJ9 VM (restages host automatically)
SWEEP_IN=simulator tools/sweep.sh sample 10
```

For decoded-page counts, put `--read-pages` on the arguments file line after the delay and before
the jar paths. The Debug app's sweep runner fetches the first three pages of the selected chapter
(or all pages if shorter). Each successful `pageRead` row records an image decoded by the native
image backend. An image download alone produces only a `pageImage` row.

Sweep outputs and downloaded jars stay in gitignored `build/`. State clearly before running a sweep against live external sites.

### Parallel sweep on the Mac (opt-in)

Without `SWEEP_WORKERS` the sweep is unchanged: one extension and one request at a time, a 1.5 s pause before every step. `SWEEP_WORKERS=N` (1–64) runs N long-lived OpenJ9 worker processes instead (`tools/sweep-parallel.py`), each walking one extension at a time, biggest extensions (most sources) first. Extensions whose home site is already being walked wait for that walk. Requests to the **same host** start at least `SWEEP_GAP_MS` (default 1500) apart **across all workers**; different hosts never wait for each other, and steps that make no request do not wait at all.

```bash
# Full sweep of every SAFE extension with 32 workers (same steps as the serial sweep; no time limit,
# a progress checkpoint every 5 minutes)
SWEEP_WORKERS=32 tools/sweep.sh all

# The same, leaving out extensions already finished in earlier result files (colon-separated)
SWEEP_WORKERS=32 SWEEP_SKIP=build/sweep-results/<earlier>.tsv tools/sweep.sh all

# Quick check: popular, series details and chapters, pages, first image; stops after 300 s by default
SWEEP_WORKERS=32 SWEEP_STEPS=first-image tools/sweep.sh all
SWEEP_WORKERS=32 SWEEP_STEPS=first-image SWEEP_BUDGET=600 tools/sweep.sh all

# Continue a run that was stopped (time budget, Ctrl-C) or whose machine went to sleep
SWEEP_WORKERS=32 SWEEP_RESUME=build/sweep-results/<run>.tsv tools/sweep.sh all
```

Other options: `SWEEP_BUDGET=S` (hard limit in seconds for any run; `0` = none), `SWEEP_MAX_SOURCES=K`, `SWEEP_PROGRESS=S` (checkpoint interval), `SWEEP_JAVA_OPTS` (e.g. `-Xmx1g`). Ctrl-C stops the workers cleanly and writes the report.

Files next to `<run>.tsv`:

| File | Contents |
|---|---|
| `<run>.tsv` | Rows of **finished** extensions only, each extension in one piece, same 7 columns as the serial sweep |
| `<run>.tsv.done` | Finished jars (the serial sweep writes one too); `SWEEP_SKIP` and `SWEEP_RESUME` use it |
| `<run>.tsv.partial.tsv` | Rows of walks that were stopped or whose worker died (not merged) |
| `<run>.tsv.report.txt` | Finished, failed (worker died twice), incomplete (stopped half way) and pending (never started) extensions |
| `<run>.tsv.work/` | Worker logs (`wNN.log`), per-host pacing state, the jar list |

A worker that dies in the middle of an extension is replaced and the extension tried once more; if it dies again the extension gets one `worker FAIL` row. A call that ignores the runner's cancel after its time limit cuts the walk short (later sources are skipped): the worker is replaced, the extension tried once more, and if it hangs again it stays **unfinished** (rows in `.partial.tsv`, not in `.done`, listed in the report) so a later `SWEEP_RESUME` or `SWEEP_SKIP` walks it again. The serial sweep likewise leaves such a walk out of its `.done`. When the run stops (budget, Ctrl-C, an error in the coordinator), every worker is asked to end at once and any still running after 10 s are killed together. Exit status 3 means work is left (1 on a coordinator error, with the report still written); the report shows the `SWEEP_RESUME` command.

`SWEEP_SKIP` with an older result file that has no `.done` list walks that file's **last** extension again, since it may have been stopped half way.

**Pacing coverage:** a request is let through only when the host's last request is at least the gap old, checked under a cross-process file lock, so waiters that wake late together (a paused process, a Mac waking from sleep) still go one gap apart; waits end early when the call is cancelled. The per-host gap is an OkHttp network interceptor, so it covers every request made through the host's client or clients derived from it (`client.newBuilder()`), including each redirect hop and retry, keyed by the request's host name. It does **not** cover clients an extension builds from scratch, other transports, or two host names that are really the same server. It is only installed when the sweep sets `shukan.sweep.pacingDir`; the app, the Simulator sweep and the contract tests never do.

Offline tests and benchmark of the parallel sweep (fixture site on 127.0.0.1):

```bash
(cd host && ./sweep-tests.sh /opt/homebrew/opt/openjdk@21/bin/java)
(cd host && ./sweep-tests.sh openj9)
(cd host && ./sweep-tests.sh openj9 --bench 1,2,8,16,24,32 --bench-jars 64 --latency 50)
```

## 4. Physical Device & Archive Checks

- **Device launch & screenshot:**
  ```bash
  xcrun devicectl device process launch --console --terminate-existing --device <id> com.shukanreader.app
  xcrun devicectl device capture screenshot --device <id> --destination /tmp/device.png
  ```
- **Copy app container files off a device:**
  ```bash
  xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
    --domain-identifier com.shukanreader.app --source <path> --destination <local-dir>
  ```
- **String Catalog sync** (required after command-line Xcode builds if localized strings changed):
  run `xcrun xcstringstool sync` with the build's `.stringsdata` files (see [app/README.md](../app/README.md)).
- **Archive & mandatory exported-symbol check** (before every TestFlight / App Store upload):
  ```bash
  (cd app && xcodebuild archive -project Shukan.xcodeproj -scheme Shukan -configuration Release \
    -destination 'generic/platform=iOS' -archivePath ../build/archive/Shukan.xcarchive -allowProvisioningUpdates)
  tools/check-exported-symbols.sh build/archive/Shukan.xcarchive/Products/Applications/Shukan.app/Shukan
  ```
  The VM looks up its own symbols via `dlsym`; `STRIP_STYLE = non-global` keeps them exported. Always test the archived build, not only Xcode's unstripped Release build.

### M8a Java / URLSession image comparison

Use a single signed Debug build and a fresh process for each run. Pin the extension version,
source, series, chapter, and page indices. Run Java, URLSession, URLSession, Java on the same
network. Keep the device paired, unlocked, and in the same power and thermal conditions. The probe samples
its process physical footprint every 20 ms and reports before, peak, and after bytes for each phase.

For exact page selection and fallback counts use the test-only `TransportImageProbe`. Compile
the host test classes offline and stage the test runner jar **after** staging the host:

```bash
(cd host && ./gradlew --offline testClasses)
runtime/55-stage-host.sh --offline
jar --create --file build/ios-runtime/host/m8a-image-probe.jar \
  -C host/build/classes/kotlin/test shukan/host/transport \
  -C build/m8a-probe image-probe.json
```

Create `build/m8a-probe/image-probe.json` locally with keys `extension`, `source`, `series`,
`chapter`, `singlePage`, and `concurrentPages`. Extension, source, series, and chapter names
are exact matches (case-insensitive). Use one-based page numbers and two to four distinct
concurrent pages. Build and install the signed Debug app once with the jar staged. Keep this
probe build separate from regular builds or archives. The extension is read from the existing
installation on the device. The probe uses a temporary host directory and image outputs.

In the device workflow, start the app with
`--sweep resource:image-probe.json --runner shukan/host/transport/TransportImageProbe`.
Append `--http-transport urlsession` only for the URLSession arm. Run each arm from a fresh
process. Verify the transport line first. The probe exits after printing both phase durations,
per-page response routes, durations or failures, output sizes and hashes, and counts for native exchanges
and early TLS/ATS fallbacks. Checksums run after each phase timing ends. Report each arm's
raw results, including unknown routes (for example, a synthetic response), bypasses and fallback counts,
together with any source or network changes. Use offline localhost fixtures for general verification and announce live site
traffic before running this device comparison.


## 5. Pre-Commit Public-Hygiene Check

Before every commit, verify tracked files contain **no** personal references (names, emails, `/Users/...` paths, device IDs, Apple team IDs in docs/comments) and **no** references to any real third-party extension repository (names, URLs, signing keys, specific extensions or sites):

```bash
# Check for accidental local home paths or email-like strings in tracked docs
git grep -n '/Users/' -- ':!*.pbxproj'
git grep -n 'Co-Authored-By' -- '*.md'
```

If you maintain local forbidden-pattern checks (for example, repository names or key prefixes stored in optional local private notes, or a local `tools/check-public-hygiene.sh` script reading patterns from a gitignored file), run those before every commit and confirm they return no matches.

## 6. Reading Apple Documentation

Apple developer documentation pages are rendered by JavaScript; plain web fetches often return only titles. Fetch the structured JSON directly instead:

```bash
curl -s "https://developer.apple.com/tutorials/data/documentation/<path>.json" | ~/.local/bin/python3 -I -m json.tool
```

Example `<path>`: `bundleresources/describing-use-of-required-reason-api` or `security/complying-with-encryption-export-regulations`.
