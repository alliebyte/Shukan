# ShukanBridge

The Swift side of the bridge to the Kotlin extension host, as specified in
`../../../docs/bridge-contract.md`: typed models (`Manga`, `Chapter`, `Page`, `Filter`, ...),
`ExtensionService` (one `async` function per bridge method, cancellation, error mapping), the
`HostTransport` protocol, and the `PageImageProvider` interface with its Java implementation.
It also holds the UI-free logic the screens share, so it is tested on the Mac: list paging
(`MangaPaging`), the series screen's values (`SeriesDetails`), and the reader's reading modes, tap
zones, chapter order and transitions, preload order and page preloader (`ReaderNavigation`,
`PagePreloader`).

Pure Swift: no UI and no Java. The transport that really calls into the Java VM lives in the app
(`app/Shukan/ShukanJava.c` and its Swift wrapper); the tests use a transport that replays the
recorded fixtures in `../../../docs/bridge-fixtures`.

```bash
cd app/Packages/ShukanBridge
swift test      # on the Mac; no phone, no Java VM
```

Swift 6 language mode, iOS 26 and macOS 26 or later. No dependencies beyond Apple's frameworks.
