<p align="center">
  <img src=".github/assets/icon.png" width="128" height="128" alt="Shūkan app icon">
</p>

<h1 align="center">週刊 Shūkan</h1>

<p align="center">
  <strong>A native manga reader for iPhone and iPad that runs Mihon extensions.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-26%2B-141414?logo=apple&logoColor=white" alt="iOS 26 or later">
  <img src="https://img.shields.io/badge/iPhone%20%26%20iPad-141414" alt="iPhone and iPad">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/licence-MPL--2.0-C8202F" alt="MPL-2.0 licence">
  <img src="https://img.shields.io/badge/status-early%20development-E8D9A8" alt="Early development">
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#install">Install</a> ·
  <a href="#building">Building</a> ·
  <a href="#contributing">Contributing</a> ·
  <a href="#licence">Licence</a>
</p>

---

**Shūkan** (週刊, "weekly", as in a weekly manga magazine) is a free, open-source manga reader
built for iOS from the ground up. It runs unmodified [Mihon](https://mihon.app) extensions inside
an embedded Java virtual machine, while everything you see and touch (browsing, the reader,
your library) is native SwiftUI.

> [!NOTE]
> Shūkan is in early development. [Join the TestFlight beta](https://testflight.apple.com/join/ZX5qbWY5).

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🧩 Extensions</h3>
      Add an extension repository by URL, then install, update and remove extensions, filtered by
      language. Shūkan verifies downloads against the repository's signing key and converts
      extension APKs on the device when a repository supplies no jar. Adult extensions stay
      hidden unless you opt in.
    </td>
    <td width="50%" valign="top">
      <h3>🔎 Browse</h3>
      Installed sources grouped by language. Each source has Popular and Latest grids with endless
      paging, its own filters and in-source search.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>📖 Series</h3>
      Cover, details, description and the full chapter list for every series.
    </td>
    <td width="50%" valign="top">
      <h3>🗞️ Reader</h3>
      Four reading modes, pinch and double-tap zoom, tap zones, page preloading, a page slider and
      seamless moves to the next or previous chapter.
    </td>
  </tr>
</table>

### Reading modes

| Mode | How it reads |
|---|---|
| **Right to Left** | Paged, the traditional manga direction (the default) |
| **Left to Right** | Paged, for comics and western releases |
| **Vertical** | Paged, turning top to bottom |
| **Webtoon** | One continuous vertical scroll for long-strip comics |

**On the way:** a library with reading progress and history, categories, chapter updates, downloads
and iCloud sync.

## How it works

Mihon extensions are written for Android, in Kotlin and Java. Shūkan keeps Java strictly as a
sandbox for running them and does everything else natively.

```mermaid
flowchart LR
    subgraph app["SwiftUI app (native)"]
        UI["Browse · Series · Reader"]
        IMG["Image decoding & caching"]
    end
    subgraph vm["Embedded OpenJ9 Java 17 VM (interpreter only)"]
        HOST["Kotlin extension host<br/>Mihon API + Android stand-ins"]
        EXT["Mihon extensions (.jar)"]
    end
    UI <-->|"one JSON request,<br/>one JSON answer"| HOST
    HOST --> EXT
    EXT -->|HTTP| WEB(("Sources"))
    IMG <-->|page images| HOST
```

- **Native everywhere it matters.** UI, storage, the reader and image handling are Swift. There is
  no local web server and no web view UI.
- **An embedded Java VM.** [Eclipse OpenJ9](https://eclipse.dev/openj9/) (Java 17) is built from
  source for iOS, runs as an interpreter only (no JIT) and is statically linked into the app.
- **A small, testable bridge.** The app and the extension host talk through a single
  JSON-in, JSON-out call, specified in [docs/bridge-contract.md](docs/bridge-contract.md) and
  checked by recorded fixtures on both sides.

## Repository layout

| Path | What's inside |
|---|---|
| [`app/`](app/README.md) | The SwiftUI app, the C glue that starts Java, and the Swift packages `ShukanBridge` and `ShukanExtensions` |
| [`host/`](host/README.md) | The Kotlin extension host: the Mihon API, Android stand-ins and the bridge contract tests |
| [`runtime/`](runtime/README.md) | Scripts and patches that build the OpenJ9 VM for iOS devices and the Simulator |
| [`docs/`](docs/) | The bridge contract and its fixtures, machine setup and the verification guide |
| `tools/` | The extension compatibility sweep, the release symbol check and the icon generator |

## Install

Shūkan needs iOS or iPadOS 26 or later. There are two ways to get it.

### TestFlight (recommended)

1. Open the [TestFlight join link](https://testflight.apple.com/join/ZX5qbWY5) on your iPhone or iPad
   and install TestFlight if you don't have it.
2. Tap **Install**. Updates arrive through TestFlight.

### Sideload with AltStore, SideStore or Feather

Sideloading signs the app with your own Apple ID, so no developer account is needed. Free Apple IDs
expire the signature after 7 days; the tool renews it automatically while your device can reach
your computer or the tool's refresh service.

**Add the Shūkan source.** Each button adds the source in one tap. Each tool then offers Shūkan for
install and shows updates whenever a new release is published.

| Tool | Add the source |
|---|---|
| **AltStore** | [![Add to AltStore](https://img.shields.io/badge/Add%20to-AltStore-2b6cb0?style=for-the-badge&logo=apple&logoColor=white)](altstore://source?url=https%3A%2F%2Fgithub.com%2Falliebyte%2FShukan%2Freleases%2Flatest%2Fdownload%2Fsource.json) |
| **SideStore** | [![Add to SideStore](https://img.shields.io/badge/Add%20to-SideStore-5b3fd1?style=for-the-badge&logo=apple&logoColor=white)](sidestore://source?url=https%3A%2F%2Fgithub.com%2Falliebyte%2FShukan%2Freleases%2Flatest%2Fdownload%2Fsource.json) |
| **Feather** | [![Add to Feather](https://img.shields.io/badge/Add%20to-Feather-0f766e?style=for-the-badge&logo=apple&logoColor=white)](feather://source/https://github.com/alliebyte/Shukan/releases/latest/download/source.json) |

Tapping a button opens the tool. If it doesn't, copy this source URL and paste it into the tool's
**Sources** (or **Repositories**) screen:

```
https://github.com/alliebyte/Shukan/releases/latest/download/source.json
```

**Install Shūkan from the source.** Open the Shūkan entry in the tool's Sources tab and tap
**Get** (AltStore, SideStore) or **Install** (Feather).

**Install a release by hand.** Each [release](https://github.com/alliebyte/Shukan/releases) has an
unsigned `Shukan-<version>.ipa`. Download it to your computer or phone, then import it into your
tool (AltStore and SideStore: **My Apps**, then **+**; Feather: **+** on the Files tab). Any other
IPA installer works too, such as Sideloadly.

> [!NOTE]
> A sideloaded copy may not have iCloud sync, which needs the paid developer programme. TestFlight
> builds are the full version.

## Building

You need an Apple-silicon Mac with **Xcode 27.1 or later**, Homebrew and a few build tools. The full
list is in [docs/setup.md](docs/setup.md).

```bash
# 1. Build the Java VM for iOS and the Simulator (once; it takes a while)
runtime/build-all.sh

# 2. Run the Swift package tests
(cd app/Packages/ShukanBridge && swift test)
(cd app/Packages/ShukanExtensions && swift test)

# 3. Build the app for the Simulator
cd app && xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
```

Simulator builds run the real Java VM, so extensions work there too. Every check, including the
Kotlin contract tests, is described in [docs/verify.md](docs/verify.md).

### Build an IPA for your own device

The release workflow ([`.github/workflows/release.yml`](.github/workflows/release.yml)) builds an
unsigned IPA. You can do the same locally, then sign and install it with AltStore, SideStore,
Feather or Xcode:

```bash
IOS_SDKS=iphoneos runtime/build-all.sh   # device runtime only
xcodebuild archive -project app/Shukan.xcodeproj -scheme Shukan -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/Shukan.xcarchive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
mkdir -p build/ipa/Payload && cp -R build/Shukan.xcarchive/Products/Applications/Shukan.app build/ipa/Payload/
ditto -c -k --sequesterRsrc --keepParent build/ipa/Payload build/Shukan.ipa
```

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and
[AGENTS.md](AGENTS.md) first. They cover the engineering rules, the licence policy and the
hygiene checks every commit has to pass.

## Content and extensions

Shūkan ships with one extension, **Komga**, from its own
[shukan-extensions](https://github.com/alliebyte/shukan-extensions) repository. On first launch it
connects to the public [Komga demo server](https://komga.org), so you can try the reader at once;
switch it to your own Komga server in the source's settings. No other extension or repository is
built in. Shūkan does not host or distribute any other content. Whatever you add is your own
choice, and adult content stays hidden unless you turn it on. Shūkan is an independent project and
is not affiliated with Komga, Mihon or any extension or source.

## Licence

Shūkan's code is licensed under the **[Mozilla Public License 2.0](LICENSE)**. You may use, change
and share it, but if you distribute changed versions of its files, you must publish the source of
those files under the same licence. Files adapted from other projects, such as
[Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server), keep their own licences; where each
one came from is recorded in [host/NOTICE.md](host/NOTICE.md).

**Name and icon.** The licence covers the code, not the branding. The name 週刊 Shūkan and the app
icon are not licensed for use by forks or other apps. If you publish a fork, please give it its
own name and icon.

<p align="center">
  <sub>Built with SwiftUI, Kotlin and Eclipse OpenJ9.</sub>
</p>
