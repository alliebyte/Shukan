// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanExtensions

/// The made-up index files in Resources, shaped like a real repository's.
enum Resource {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Resources/\(name)", withExtension: nil))
        return try Data(contentsOf: url)
    }

    static func index(_ name: String = "index-sample.json") throws -> RepoIndex {
        try RepoIndex.decode(data(name))
    }
}

@Suite struct RepoIndexTests {
    @Test func decodesTheSampleIndex() throws {
        let index = try Resource.index()
        #expect(index.name == "Example Repo")
        #expect(index.badgeLabel == "EX")
        #expect(index.signingKey == "0123456789abcdeffedcba98765432100123456789abcdeffedcba9876543210")
        #expect(index.website == URL(string: "https://example.org"))
        #expect(index.extensions.count == 9)
        #expect(index.skippedWithoutArtifact == 0)

        let comics = try #require(index.extensions.first { $0.name == "Example Comics" })
        #expect(comics.packageName == "eu.kanade.tachiyomi.extension.en.examplecomics")
        #expect(comics.versionCode == 106003)
        #expect(comics.versionName == "1.6.3")
        #expect(comics.extensionLib == "1.6")
        #expect(comics.contentWarning == .safe)
        #expect(comics.jarURL?.absoluteString == "https://example.org/releases/tachiyomi-en.examplecomics-v1.6.3.jar")
        #expect(comics.iconURL?.absoluteString == "https://example.org/icons/en.examplecomics.png")
        #expect(comics.language == "en")
        #expect(comics.sources == [CatalogSource(id: "1000000000000000001", name: "Example Comics", language: "en",
                                                 homeURL: URL(string: "https://comics.example.org"))])
    }

    @Test func decodesAPKOnlyIndex() throws {
        let index = try Resource.index("index-apk-entries-only.json")
        let item = try #require(index.extensions.first)
        #expect(item.jarURL == nil)
        #expect(item.apkURL?.absoluteString == "https://example.org/releases/tachiyomi-en.onlyandroid-v1.6.0.apk")
    }

    @Test func versionCodeMayBeANumber() throws {
        let zebra = try #require(try Resource.index().extensions.first { $0.name == "Zebra Manga" })
        #expect(zebra.versionCode == 14002)
        #expect(zebra.iconURL == nil)
    }

    @Test func languageComesFromThePackageName() throws {
        let index = try Resource.index()
        func language(_ name: String) -> String? { index.extensions.first { $0.name == name }?.language }
        #expect(language("Many Tongues") == "all")
        #expect(language("Leitura") == "pt")      // its source says pt-BR
        #expect(language("Ēto Yomu") == "ja")
    }

    @Test func languageFallsBackToTheSources() {
        let one = [CatalogSource(id: "1", name: "A", language: "fr", homeURL: nil)]
        let two = one + [CatalogSource(id: "2", name: "B", language: "de", homeURL: nil)]
        #expect(CatalogExtension.language(packageName: "org.example.reader", sources: one) == "fr")
        #expect(CatalogExtension.language(packageName: "org.example.reader", sources: two) == "all")
    }

    @Test func contentWarnings() throws {
        let index = try Resource.index()
        func warning(_ name: String) -> ContentWarning? { index.extensions.first { $0.name == name }?.contentWarning }
        #expect(warning("Mixed Bag") == .mixed)
        #expect(warning("After Dark") == .nsfw)
        #expect(warning("Strange Label") == .unknown)
        #expect(ContentWarning.unknown.isAdult)
        #expect(!ContentWarning.safe.isAdult)
    }

    @Test(arguments: [
        ("index-mihon-apk.json", RepoIndexError.legacyNeedsSigningKey),
        ("index-unsigned.json", .unsigned),
        ("not-json.html", .notJSON),
        ("not-an-index.json", .notAnIndex),
    ])
    func refusesUnusableFiles(file: String, expected: RepoIndexError) throws {
        let data = try Resource.data(file)
        #expect(throws: expected) { try RepoIndex.decode(data) }
    }

    @Test func signingKeyFormats() {
        let hex = "0123456789abcdeffedcba98765432100123456789abcdeffedcba9876543210"
        #expect(RepoIndex.normalisedKey(hex.uppercased()) == hex)
        #expect(RepoIndex.normalisedKey("01:23:45") == nil)
        #expect(RepoIndex.normalisedKey(String(hex.dropLast()) + "z") == nil)
        #expect(RepoIndex.normalisedKey("") == nil)
    }

    @Test func protobufFormGivesTheSameIndex() throws {
        let fromProtobuf = try Resource.index("index-sample.pb")
        #expect(fromProtobuf == (try Resource.index()))
        #expect(fromProtobuf.extensions.first { $0.name == "Strange Label" }?.contentWarning == .unknown)
    }

    @Test func damagedProtobufIsRefused() throws {
        var data = try Resource.data("index-sample.pb")
        data[data.count / 2] ^= 0xff
        #expect(throws: RepoIndexError.notAnIndex) { try RepoIndex.decode(data) }
        #expect(throws: RepoIndexError.notAnIndex) { try RepoIndex.decode(data.prefix(40)) }
    }

    @Test func repoJSONPointsToTheIndex() throws {
        let document = try RepoDocument.read(try Resource.data("repo-sample.json"),
                                             from: URL(string: "https://stub.example/repo/repo.json")!)
        #expect(document == .pointer(index: URL(string: "https://stub.example/repo/index.pb")!,
                                     signingKey: "0123456789abcdeffedcba98765432100123456789abcdeffedcba9876543210"))
    }

    /// A real repository's index.pb and index.json, if this checkout has copies in
    /// `build/extensions/real-repo/` (`build/` is not in git): both forms must give exactly the same index.
    @Test func realProtobufMatchesRealJSONIfPresent() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        let folder = url.appending(path: "build/extensions/real-repo")
        guard let pb = try? Data(contentsOf: folder.appending(path: "index.pb")),
              let json = try? Data(contentsOf: folder.appending(path: "index.json")) else { return }
        let a = try RepoIndex.decode(pb)
        let b = try RepoIndex.decode(json)
        #expect(a.extensions.count == b.extensions.count)
        #expect(a.extensions.count > 1000)
        for (x, y) in zip(a.extensions, b.extensions) where x != y {
            Issue.record("differs: \(x.packageName)")
        }
        #expect(a == b)
    }

    /// The copy of a real index kept from the compatibility sweep, if this checkout has it
    /// (`build/` is not in git). Checks the decoder against the full real file, offline.
    @Test func decodesTheRealIndexIfPresent() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }   // file, tests, Tests, package, Packages, app
        let file = url.appending(path: "build/extensions/index.json")
        guard let data = try? Data(contentsOf: file) else { return }
        let index = try RepoIndex.decode(data)
        #expect(index.extensions.count > 1000)
        #expect(index.skippedWithoutArtifact == 0)
        #expect(index.extensions.allSatisfy { $0.contentWarning != .unknown })
        #expect(index.extensions.allSatisfy { !$0.language.isEmpty && $0.versionCode > 0 })
    }
}
