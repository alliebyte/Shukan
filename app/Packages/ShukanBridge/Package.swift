// swift-tools-version: 6.2
import PackageDescription

// The Swift side of the bridge to the Kotlin extension host (docs/bridge-contract.md): typed
// models, the ExtensionService, and the page-image-provider interface. Pure Swift, no UI, no
// Java: the real transport (JNI) lives in the app, and the tests run on the Mac with a
// transport that replays the recorded fixtures in docs/bridge-fixtures.
let package = Package(
    name: "ShukanBridge",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ShukanBridge", targets: ["ShukanBridge"]),
    ],
    targets: [
        .target(name: "ShukanBridge"),
        .testTarget(name: "ShukanBridgeTests", dependencies: ["ShukanBridge"]),
    ]
)
