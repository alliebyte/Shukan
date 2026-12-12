// swift-tools-version: 6.2
import PackageDescription

// Extension repositories and installed extensions: reading a repository's index, saving the repos
// the user added, filtering the catalogue by language, content warning and name, and installing,
// updating and removing extensions. Pure Swift, no UI and no Java: the signature check goes through
// ShukanBridge's ExtensionService behind a protocol, so the tests run on the Mac with `swift test`.
let package = Package(
    name: "ShukanExtensions",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ShukanExtensions", targets: ["ShukanExtensions"]),
    ],
    dependencies: [
        .package(path: "../ShukanBridge"),
    ],
    targets: [
        .target(name: "ShukanExtensions", dependencies: ["ShukanBridge"]),
        .testTarget(name: "ShukanExtensionsTests", dependencies: ["ShukanExtensions"],
                    resources: [.copy("Resources")]),
    ]
)
