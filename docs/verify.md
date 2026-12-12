<!-- Status: Tracked (public, contributor-facing). -->

# Build, Test & Verification Guide

Run checks relevant to your change from the repo root; stop at the first failure.

## 1. Core Test Suite

```bash
# Swift packages (fast, offline)
(cd app/Packages/ShukanBridge && swift test)
(cd app/Packages/ShukanExtensions && swift test)

# Kotlin host contract tests (HotSpot 21 + embedded OpenJ9; offline, 127.0.0.1 only)
(cd host && JAVA_HOME=/opt/homebrew/opt/openjdk@21 ./contract-tests.sh /opt/homebrew/opt/openjdk@21/bin/java)
(cd host && ./contract-tests.sh openj9)

# Restage host jars after any host/ change (app build refuses stale jars)
runtime/55-stage-host.sh

# Fetch pinned bundled extensions (once; Release builds require them)
runtime/60-fetch-bundled-extensions.sh

# iOS Simulator build (Apple Silicon; runs real OpenJ9 VM)
# For iPad: -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)'
(cd app && xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build)
```

## 2. Simulator CLI & Debug Launch Arguments

Debug builds accept launch arguments (`app/Shukan/Diagnostics/DebugLaunch.swift`) and allow `http://127.0.0.1` repo URLs; Release builds ignore both.

```bash
APP=<DerivedData>/Build/Products/Debug-iphonesimulator/Shukan.app
xcrun simctl boot 'iPhone 18 Pro'
xcrun simctl install booted "$APP"

# Bridge diagnostics / extension actions / screenshot
xcrun simctl launch --console-pty booted com.shukanreader.app --open diagnostics --extension /path/to/ext.jar
xcrun simctl launch booted com.shukanreader.app --open extensions --install <packageName>
xcrun simctl io booted screenshot /tmp/shukan-sim.png

# Real WebKit Cloudflare/WebView checks (build testClasses & restage host first)
~/.local/bin/python3 -I tools/web-fixture.py 18775 &
echo http://127.0.0.1:18775 > /tmp/web-checks.txt
xcrun simctl launch --console-pty booted com.shukanreader.app --sweep /tmp/web-checks.txt \
  --runner shukan/host/web/WebDeviceChecksKt --classpath "$PWD/host/build/classes/kotlin/test"
```

## 3. Compatibility Sweep

Outputs stay in gitignored `build/`. Announce before sweeping live external sites.

```bash
tools/sweep.sh sample 10                       # serial on Mac OpenJ9 (or `all`)
SWEEP_IN=simulator tools/sweep.sh sample 10    # inside iOS Simulator VM
SWEEP_WORKERS=32 tools/sweep.sh all            # parallel on Mac (per-host pacing via SWEEP_GAP_MS=1500)
SWEEP_WORKERS=32 SWEEP_STEPS=first-image SWEEP_BUDGET=600 tools/sweep.sh all
SWEEP_WORKERS=32 SWEEP_RESUME=build/sweep-results/<run>.tsv tools/sweep.sh all
```

- Parallel-only flags (require `SWEEP_WORKERS`): `SWEEP_BUDGET=S`, `SWEEP_MAX_SOURCES=K`, `SWEEP_PROGRESS=S`, `SWEEP_JAVA_OPTS`. `SWEEP_SKIP=<file.tsv>` also works. For decoded-page (`pageRead`) counts, add `--read-pages` after the delay and before jar paths in the run's `*-arguments.txt` file and relaunch with `--sweep <file> --classpath "$classpath"` (from `cd host && ./gradlew -q --offline printContractTestPaths | sed -n 's/^CLASSPATH=//p'`); relaunching truncates the output TSV and its `.done` file, so change the output path on line 1 or copy both files first.
- Offline sweep tests: `(cd host && ./sweep-tests.sh openj9)` (or pass HotSpot 21 path).

## 4. Physical Device & Archive Checks

```bash
# Launch, screenshot, copy container files
xcrun devicectl device process launch --console --terminate-existing --device <id> com.shukanreader.app
xcrun devicectl device capture screenshot --device <id> --destination /tmp/device.png
xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
  --domain-identifier com.shukanreader.app --source <path> --destination <local-dir>

# Archive & mandatory exported-symbol check (required before TestFlight/App Store upload)
(cd app && xcodebuild archive -project Shukan.xcodeproj -scheme Shukan -configuration Release \
  -destination 'generic/platform=iOS' -archivePath ../build/archive/Shukan.xcarchive -allowProvisioningUpdates)
tools/check-exported-symbols.sh build/archive/Shukan.xcarchive/Products/Applications/Shukan.app/Shukan
```

- `STRIP_STYLE = non-global` keeps VM `dlsym` symbols; always verify the archived build.
- After CLI builds changing localized strings, run `xcrun xcstringstool sync` with the `.stringsdata` files.
- Experimental URLSession transport: pass `--http-transport urlsession` on a Debug build (off by default; for A/B device probes, package `host/src/test/kotlin/shukan/host/transport/TransportImageProbe.kt` + `image-probe.json` into a staged jar and launch with `--sweep resource:image-probe.json --runner shukan/host/transport/TransportImageProbe`).

## 5. Pre-Commit Public-Hygiene Check

Run before every commit (must print nothing):

```bash
git grep -nE '/Users/[^.[:space:]\[]' -- ':!*.pbxproj'
git grep -nE '^[[:space:]]*Co-Authored-By:' -- '*.md'
```

Also run any local gitignored forbidden-pattern hygiene check if present in your checkout.

## 6. Apple Documentation (JSON)

Apple docs pages are JS-rendered; fetch structured JSON directly:

```bash
curl -s "https://developer.apple.com/tutorials/data/documentation/<path>.json" | ~/.local/bin/python3 -I -m json.tool
```
