# app: the Shūkan iOS app

The Xcode project (`Shukan.xcodeproj`, scheme `Shukan`). Bundle ID `com.shukanreader.app`, iOS 26.0
or later, iPhone and iPad. Everything except the Java extension sandbox is Swift; Java is started
from `Shukan/ShukanJava.c` (see `../runtime/README.md` for how the VM is linked in and
`../host/README.md` for the Kotlin side).

## Building

The project links and bundles files that `../runtime/build-all.sh` creates under
`../build/ios-runtime/` (the static runtime library, the Java class library and the host jars; no extension is bundled). On a fresh checkout run that first; it takes a while.

```bash
cd app
xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'id=<device id>' -allowProvisioningUpdates build
```

Device builds need your Apple Developer team in `Signing.local.xcconfig` (gitignored), e.g.
`DEVELOPMENT_TEAM = ABCDE12345`; see [../docs/setup.md](../docs/setup.md).

**Simulator builds run the real Java.** `../runtime/build-all.sh` also builds the runtime for the
Simulator (`../build/ios-runtime-iphonesimulator/`), and the project links it in Simulator builds
through `[sdk=iphonesimulator*]` variants of `LIBRARY_SEARCH_PATHS` and `HEADER_SEARCH_PATHS`
(Apple-silicon Macs only: the runtime is arm64, so `EXCLUDED_ARCHS[sdk=iphonesimulator*]` leaves x86_64 out). Device builds are unchanged.

```bash
xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
```

### Checking the app in the Simulator

Debug builds take launch arguments for checks from the command line
(`Shukan/Diagnostics/DebugLaunch.swift`); a Release build ignores them. A Simulator app can read
the Mac's files, so jar paths can point anywhere on the Mac.

```bash
APP=<DerivedData>/Build/Products/Debug-iphonesimulator/Shukan.app
xcrun simctl boot 'iPhone 18 Pro'; xcrun simctl install booted "$APP"
xcrun simctl launch --console-pty booted com.shukanreader.app --open diagnostics \
  --extension /path/to/extension.jar          # the bridge diagnostics, walking that extension
xcrun simctl launch booted com.shukanreader.app --open extensions   # the extension catalogue
xcrun simctl launch booted com.shukanreader.app --open extensions \
  --install <packageName>                     # or --update, --remove, --mark-outdated
xcrun simctl io booted screenshot screen.png
```

`--open diagnostics` runs the bridge diagnostics at launch (VM start, self-test and the extension
steps, for the first installed extension or the jar given with `--extension`) and prints each step
to the console. `--install`, `--update`, `--remove` and `--mark-outdated` do what the Extensions
screen's buttons do for one package and print the outcome. Debug builds also accept
`http://127.0.0.1` repositories, so a local copy of an index (with its jar addresses pointing at the
same local server) can be served with `python3 -m http.server` and added through Extensions. The compatibility sweep
runs in the Simulator with `SWEEP_IN=simulator ../tools/sweep.sh sample 10` (see that script): it
builds and installs the app and launches it with `--sweep`, which walks the extensions on the
iOS build of the VM and exits. The Simulator does not replace the device checks in the project
plan.

## Storage

The Library and extension manager share a SwiftData container in Application Support. Both
configurations have CloudKit disabled. Shared.store holds saved series, categories, memberships,
repositories and installed versions. Local.store holds jar filenames, sizes, hashes and conversion
flags. The files in Extensions/jars stay in place. On first launch the extension manager imports
the previous JSON lists, retaining the originals as recovery copies. A receipt in Shared.store
prevents later launches from replaying them, even after all records have been removed.

Series identity is the source ID and original series URL. A saved series keeps its original bridge
input (including memo) and display metadata. Opening it fetches chapters again. Grouping by status
uses publication status. Category membership is many-to-many and removing a category keeps its series.

## Code layout

- `Shukan/ShukanJava.c` starts the Java VM and carries the bridge: a pool of worker threads that
  pass request documents to `shukan.host.Bridge` and hand the answers back (`shukan_java_call`).
- `Shukan/JNIHostTransport.swift` is the real `HostTransport` over that C function.
- `Shukan/Natives/` holds the C and Objective-C the host's Java code calls (images, text, JavaScript,
  and `ShukanHTTP.m`, the experimental URLSession transport of the host's OkHttp client, off unless a
  Debug build is launched with `--http-transport urlsession`; see `../host/README.md`).
- `Packages/ShukanBridge` is the Swift side of the bridge contract (models, `ExtensionService`,
  page image provider); see its README. The app imports it as a local package.
- `Shukan/Screens/` holds the app shell: `RootView` (the stock tab bar: Library, Updates, Browse
  and the Search tab; on iPad a bar at the top that turns into a sidebar), one view per tab,
  `MainScreen` (large title in line with the toolbar, or under the tab bar on a full-width iPad;
  Settings button), the Settings sheet and Settings › Search. The Search tab's bottom search bar is
  built by hand, because on iOS 27 the stock bottom search field draws under the tab bar.
- `Shukan/Screens/SourceView.swift` is one source's Popular, Latest and search grid;
  `SeriesView.swift` is the series screen it opens: the grid's title and cover at once, then
  details and chapters from one `source.mangaUpdate` call with the grid's full `Manga` (memo
  included). Chapters keep the extension's order and text (`SeriesDetails` in `ShukanBridge`).
- `Shukan/Reader/` is the reader (M9, modes in M10), opened over the whole app from a chapter.
  Four reading modes, switched from the controls' mode menu and kept while the reader is open:
  right to left (the default), left to right and vertical paging in a `UIPageViewController`
  (`ReaderPager`, each page a zoomable `UIScrollView`), and webtoon, every page full width in one
  zoomable vertical scroll (`ReaderWebtoon`; a page's height comes from its image's header).
  Tap zones are thirds across the page in the horizontal modes and L-shaped in the vertical ones;
  the middle shows the controls (Close, titles, mode menu, a page slider running the way the pages
  do). Past either end of a chapter a transition names the chapter further on; going on past it
  (in webtoon: its button, or pulling past the end) opens that chapter, at its last page when
  going back. `source.pages` lists the pages; `PagePreloader` (in `ShukanBridge`) fetches the
  shown page and the four after and one before it, two at a time, through `JavaPageImageProvider`
  into `Caches/shukan-reader/`, deleted when the chapter is left or the reader closes.
  `PageDecoder` decodes the pages next to the shown one (in webtoon, the ones on screen and either
  side) off the main thread, at most 12 megapixels each, and keeps the last few.
- `Packages/ShukanExtensions` reads repository indexes, keeps the repositories and the installed
  extensions (JSON files and jars in Application Support/Extensions until the real stores arrive)
  and installs, updates and removes extensions. The host verifies the download's signature,
  package and version. If the repository supplies only an APK, the host converts its DEX on the
  device after verification and caches the resulting jar by the APK's SHA-256.
  `Shukan/Extensions/` holds its screens and `ExtensionsModel`.
- `Shukan/Web/` holds the web views the host asks for (M10a; `../docs/bridge-contract.md` §7.4):
  `WebBridge` receives the host's messages through `Natives/ShukanWeb.c`, `CloudflareSolve` passes a
  Cloudflare check in a hidden web view and shows it in a sheet when it needs a tap, and
  `HostWebView` is the WebKit view behind an extension's `android.webkit.WebView`. All of them hide
  in the window and report Safari's User-Agent. `SiteBrowserView` is the "Open Website" sheet of a
  source or series, where the reader can pass a check or log in; its cookies go to the host on every
  finished page and when it closes, and the host keeps them across launches (Application
  Support/host, not backed up).
- `Shukan/HostRuntime.swift` starts the one Java VM and host of the process, for the installer
  and the diagnostics alike.
- `Shukan/Diagnostics/` runs the whole bridge chain on the device and lists each step. It is
  reached from Settings › Developer and is removed or hidden before the App Store release.
  `DebugLaunch.swift` holds the Debug-only launch arguments above.
- `Shukan/Localizable.xcstrings` is the String Catalog. Xcode's editor fills it on build; after a
  command-line build, fill it with `xcrun xcstringstool sync` and the build's `.stringsdata` files.

## App icon

Edit Sunrise (primary), TideSeal and Crescent in Icon Composer. Keep the full 1024 × 1024
SVG artboards aligned within each document. After changing a design, export its default
iOS rendition at 180 × 180 pixels to the matching Preview image set in Assets.xcassets.
Settings reads the active icon from UIKit. Sunrise uses the system default (nil).


## Release builds

Release archives must pass `../tools/check-exported-symbols.sh` before upload. The VM is linked into
the executable and finds its own parts at run time by name, so the app target keeps
`STRIP_STYLE = non-global`; without it archiving strips the exported symbols and the app exits at launch.

## Privacy manifest

`Shukan/PrivacyInfo.xcprivacy` declares no tracking, no collected data, and two required-reason API
categories, checked against Apple's documentation (`NSPrivacyAccessedAPIType` and
`NSPrivacyAccessedAPITypeReasons`):

| Category | Declared | Why |
|---|---|---|
| File timestamp (`stat`, `fstat`, `lstat`, ...) | `C617.1` | The app and the Java runtime read metadata of files inside the app container and bundle only. |
| System boot time | not declared | Neither `mach_absolute_time()` nor `systemUptime` is referenced anywhere in the binary. |
| Disk space (`statfs`, `statvfs`, ...) | not declared | Left out of the Java runtime on iOS (`../runtime/patches/jdk/0003` and `omr/0006`), because no feature of the app asks about free space and Apple's reason `E174.1` requires one. The downloads milestone (M16) adds its own declaration with its own code. |
| User defaults | `CA92.1` | The app's own settings (`@AppStorage`, first the search bar position), readable only by the app. |
| Active keyboards | not declared | Not used. |

Check this again whenever the runtime or the Swift code changes what the binary calls:

```bash
nm -u Shukan.app/Shukan | grep -E "^ *_(stat|fstat|lstat|statfs|statvfs|fstatfs|fstatvfs|getfsstat|getattrlist|mach_absolute_time)"
```

Export compliance (the encryption question App Store Connect asks) is a legal declaration and is
answered by the account holder, not recorded here.
