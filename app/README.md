# app: the Shūkan iOS app

Xcode project (`Shukan.xcodeproj`, scheme `Shukan`), bundle ID `com.shukanreader.app`, iOS 26.0+, iPhone & iPad. Native SwiftUI app; Java runs only as the extension sandbox via `Shukan/ShukanJava.c` (see `../runtime/README.md` and `../host/README.md`).

## Building & Testing

Links static runtime archives and JRE built by `../runtime/build-all.sh` under `../build/ios-runtime/` (device) and `../build/ios-runtime-iphonesimulator/` (Apple Silicon Simulator — runs the real OpenJ9 VM; x86_64 excluded). Device builds need `DEVELOPMENT_TEAM = ...` in gitignored `Signing.local.xcconfig` (see [../docs/setup.md](../docs/setup.md)).

```bash
# Simulator build (for device: -destination 'id=<device id>' -allowProvisioningUpdates)
xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
```

Settings → About shows `SHUKAN_VERSION` (a build setting of the app target, both configurations: the version being worked on, so raise it after each release) and the branch the build came from. Release builds take the version from their tag and show the tag as the branch.

See [../docs/verify.md](../docs/verify.md) for Swift package tests, Debug launch args (`--open diagnostics`, `--open extensions`, `--sweep`, `--http-transport urlsession`), `127.0.0.1` local repos, and Simulator sweeps.

## Storage

Library and extensions share a SwiftData container in `Application Support` (CloudKit disabled):
- **`Shared.store`**: saved series, categories, memberships, repositories, installed versions, and a one-time JSON migration receipt.
- **`Local.store`**: jar filenames, sizes, hashes, APK conversion flags and the download queue.
- Series identity is `(sourceID, originalURL)` with original bridge input/memo preserved; saved series can open from a chapter snapshot. Category membership is many-to-many; deleting a category keeps its series.

## Downloads

Only series in the library can be downloaded: tap the download icon in a chapter list. Browse → Downloads shows queued, active, failed and completed chapters. Swipe or long-press for actions. Tapping a completed chapter opens the reader without loading the source. Deleting pages keeps reading progress.

Settings → Downloads has two switches, both off at first. **Download New Chapters** queues the chapters an update finds in library series (never the existing ones). Those wait until the app is open and, unless Only on Wi-Fi is off, for a connection that is not cellular or a hotspot; losing either puts a running one back in the queue. **Delete After Reading** deletes a download once its last page has been read and the chapter is left; bookmarked chapters and ones only marked as read are kept.

The queue runs one chapter at a time. Interrupted work starts over on launch. Failed chapters wait for manual retry. Pages live in backup-excluded `Application Support/Downloads/<UUID>/` and become readable only after every image passes validation. The reader links them into its temporary cache. Removing a series from the library deletes its downloads. Settings → Storage lists downloads by series and chapter (largest first) with swipe and bulk deletion, and clears `Library/Caches`.

## Local Files

Browse → Local Files reads CBZ, ZIP and image folders from Shūkan's folder in the Files app: `Documents` on the device and, when the app is signed with iCloud, the public folder of its iCloud Drive container. A folder is a series; each archive or image folder in it is a chapter. Import copies into the iCloud folder when there is one, and never replaces a file.

`LocalLibrary` and `ZipArchive` (`Packages/ShukanBridge`) read the files, and `LocalSource` answers like an extension's source without starting the VM. A series and its chapters are identified by their path in the folder, so renaming one makes it a new series or chapter.

## Code Layout

- `Shukan/ShukanJava.c` & `JNIHostTransport.swift` — VM boot, JNI worker pool (`shukan_java_call`), `HostTransport`.
- `Shukan/Natives/` — C/Obj-C natives registered at VM boot (ImageIO/CoreGraphics, CoreText, JavaScriptCore, `ShukanWeb.c`, experimental `ShukanHTTP.m`).
- `Packages/ShukanBridge` — Swift bridge models, `ExtensionService`, `PagePreloader`, `JavaPageImageProvider`.
- `Packages/ShukanExtensions` — Repo index parsing, extension install/update/remove, host signature verification & on-device APK→jar conversion cache.
- `Shukan/Screens/` — `RootView` (tabs on iPhone; top bar/sidebar on iPad), `MainScreen`, `SourceView`, `SeriesView`, Settings. (Search tab's bottom bar is custom due to iOS 27 overlap.)
- `Shukan/Reader/` — RTL, LTR, vertical paged (`ReaderPager`), and webtoon (`ReaderWebtoon`) modes; tap zones, chapter transitions, `PageDecoder` (off-main-thread, ≤12 MP), temp cache in `Caches/shukan-reader/`.
- `Shukan/Local/` — Local Files: the built-in source, its Browse screen and Import.
- `Shukan/Web/` — `WebBridge`, `CloudflareSolve`, `HostWebView` (Safari UA), `SiteBrowserView` (persists cookies to `Application Support/host`).
- `Shukan/HostRuntime.swift` — Process-wide VM/host singleton.
- `Shukan/Diagnostics/` — Settings › Developer diagnostics (hide/remove before App Store release) & `DebugLaunch.swift`.
- `Shukan/Localizable.xcstrings` — String Catalog; after CLI builds adding strings, run `xcrun xcstringstool sync` with `.stringsdata` files.

## App Icon

Edit `Sunrise` (primary / system default `nil`), `TideSeal`, and `Crescent` in Icon Composer (keep 1024×1024 SVG artboards aligned). Export 180×180 iOS previews to the matching Preview image set in `Assets.xcassets`.

## Release & Privacy Manifest

- **Symbol check required before upload:** `../tools/check-exported-symbols.sh` on the archived executable (`STRIP_STYLE = non-global` keeps VM `dlsym` symbols).
- **`Shukan/PrivacyInfo.xcprivacy`:** No tracking, no collected data. Required-reason APIs declared:
  - File timestamp (`stat`/`fstat`/`lstat`): `C617.1` (app container & bundle only).
  - User defaults (`@AppStorage`): `CA92.1`.
  - Disk space (`volumeAvailableCapacityForImportantUsage`): `85F4.1` (free space shown in Settings → Storage).
  - System boot time, active keyboards: **not declared**.
- Recheck binary symbols after runtime/Swift changes: `nm -u Shukan.app/Shukan | grep -E "^ *_(stat|fstat|lstat|statfs|statvfs|fstatfs|fstatvfs|getfsstat|getattrlist|mach_absolute_time)"`.

## Download regression tests

Run the app-hosted queue and reader tests on a fixture simulator with `xcodebuild -project Shukan.xcodeproj -scheme Shukan -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test` from this folder. Tests use temporary stores and a controlled image provider.
