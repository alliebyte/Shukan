// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

/// One test per fixture in docs/bridge-fixtures. Each builds the call with the typed API, so
/// the request it encodes is checked against the fixture's request, and checks the typed values
/// decoded from the fixture's response. The numbers in the names are the fixtures'.
@Suite("Bridge fixtures")
struct FixtureTests {
    private let dataDirectory = URL(fileURLWithPath: Placeholder.data)
    private let jar = URL(fileURLWithPath: Placeholder.jar)

    private func mangaStub(_ id: String, title: String? = nil, token: String? = nil) -> Manga {
        var manga = Manga(url: "/series/\(id)", title: title ?? "", thumbnailUrl: "\(Placeholder.base)/covers/\(id).png")
        if let token { manga.memo = .object(["token": .string(token)]) }
        return manga
    }

    private func chapterStub(_ id: String, token: String) -> Chapter {
        Chapter(url: "/chapter/\(id)", name: id, memo: .object(["token": .string(token)]))
    }

    // MARK: Host

    @Test("00 a call before init is refused")
    func notInitialized() async throws {
        let error = try await hostError("00-not-initialized") { try await $0.popular(source1, page: 1) }
        #expect(error.code == .notInitialized)
    }

    @Test("01 a host speaking another contract version is reported")
    func contractMismatch() async throws {
        // The service always sends version 1, so this request cannot be built from Swift; only the answer is checked.
        let error = try await hostError("01-init-contract-mismatch", checkRequest: false) { try await $0.start(dataDirectory: dataDirectory) }
        #expect(error.code == .contractMismatch)
        #expect(error.app == 99)
        #expect(error.host == 1)
    }

    @Test("02 init")
    func initialise() async throws {
        let info = try await withFixture("02-init") { try await $0.start(dataDirectory: dataDirectory) }
        #expect(info.contractVersion == 1)
        #expect(info.hostVersion == "0.1.3")
    }

    @Test("03 an unknown method")
    func unknownMethod() async throws {
        let error = try await hostError("03-unknown-method", checkRequest: false) {
            try await $0.call("host.nothing", JSONValue.object([:])) as JSONValue
        }
        #expect(error.code == .unknownMethod)
    }

    // MARK: Extensions

    @Test("04 inspect")
    func inspect() async throws {
        let info = try await withFixture("04-inspect") { try await $0.inspect(jar: jar) }
        #expect(info == ExtensionInfo(
            packageName: "shukan.contracttest", versionName: "1.0.0", versionCode: 100, extensionLib: "1.6", nsfw: true,
            entryClass: "shukan.contracttest.ContractTestFactory",
            signingKey: "fb00340ce70d85ffae755e2706e084b15f2750f32565ba3b3ee1019574c6df44"))
    }

    @Test("05 inspect a file that is not there")
    func inspectMissing() async throws {
        let error = try await hostError("05-inspect-missing-file") { try await $0.inspect(jar: URL(fileURLWithPath: "\(Placeholder.data)/nope.jar")) }
        #expect(error.code == .extensionInvalid)
    }

    @Test("06 load")
    func load() async throws {
        let loaded = try await withFixture("06-load") { try await $0.load(jar: jar) }
        #expect(loaded.info.packageName == "shukan.contracttest")
        #expect(loaded.skippedSources == 1)
        #expect(loaded.sources.map(\.id) == [source1, source2])
        #expect(loaded.sources.map(\.name) == ["Contract Test", "Contract Test JA"])
        #expect(loaded.sources.map(\.lang) == ["en", "ja"])
        #expect(loaded.sources.map(\.supportsLatest) == [true, false])
        #expect(loaded.sources.map(\.isConfigurable) == [false, true])
        #expect(loaded.sources[0].baseUrl == Placeholder.base)
    }

    @Test("07 loading again returns the same sources")
    func loadAgain() async throws {
        let first = try await withFixture("06-load") { try await $0.load(jar: jar) }
        let second = try await withFixture("07-load-again") { try await $0.load(jar: jar) }
        #expect(first == second)
    }

    @Test("08 a source that is not loaded")
    func sourceNotFound() async throws {
        let error = try await hostError("08-source-not-found") { try await $0.popular("123", page: 1) }
        #expect(error.code == .sourceNotFound)
        #expect(error.sourceId == "123")
    }

    @Test("09 a source id that is not a number")
    func sourceIDNotANumber() async throws {
        let error = try await hostError("09-source-id-not-a-number") { try await $0.popular("abc", page: 1) }
        #expect(error.code == .invalidArguments)
        #expect(error.argument == "sourceId")
    }

    // MARK: Lists

    @Test("10 filters")
    func filters() async throws {
        let filters = try await withFixture("10-filters") { try await $0.filters(source1) }
        #expect(filters == [
            .header(name: "Filters apply together"),
            .select(name: "Order", values: ["Latest", "A-Z", "Rating"], state: 0),
            .sort(name: "Sort", values: ["Title", "Date"], state: nil),
            .separator(name: ""),
            .text(name: "Author", state: ""),
            .checkbox(name: "Completed only", state: false),
            .group(name: "Genres", children: [
                .tristate(name: "Action", state: .ignore),
                .tristate(name: "Drama", state: .ignore),
                .tristate(name: "Comedy", state: .ignore),
            ]),
        ])
    }

    @Test("11 popular, page 1")
    func popularPage1() async throws {
        let page = try await withFixture("11-popular-page-1") { try await $0.popular(source1, page: 1) }
        #expect(page.hasNextPage)
        #expect(page.mangas.map(\.title) == ["Alpha", "Beta"])
        #expect(page.mangas.map(\.url) == ["/series/alpha", "/series/beta"])
        #expect(page.mangas[0].thumbnailUrl == "\(Placeholder.base)/covers/alpha.png")
        // The extension's notes come through untouched.
        #expect(page.mangas[0].memo == .object(["token": .string("t-alpha")]))
    }

    @Test("12 popular, page 2")
    func popularPage2() async throws {
        let page = try await withFixture("12-popular-page-2") { try await $0.popular(source1, page: 2) }
        #expect(!page.hasNextPage)
        #expect(page.mangas.map(\.title) == ["Gamma"])
    }

    @Test("13 page 0 is refused")
    func popularPageZero() async throws {
        let error = try await hostError("13-popular-page-zero") { try await $0.popular(source1, page: 0) }
        #expect(error.code == .invalidArguments)
        #expect(error.argument == "page")
    }

    @Test("14 latest")
    func latest() async throws {
        let page = try await withFixture("14-latest") { try await $0.latest(source1, page: 1) }
        #expect(page.mangas.map(\.title) == ["Gamma", "Alpha"])
        #expect(!page.hasNextPage)
    }

    @Test("15 latest on a source without it")
    func latestUnsupported() async throws {
        let error = try await hostError("15-latest-unsupported") { try await $0.latest(source2, page: 1) }
        #expect(error.code == .unsupported)
    }

    @Test("16 search without filters")
    func searchPlain() async throws {
        let page = try await withFixture("16-search-plain") { try await $0.search(source1, page: 1, query: "naruto") }
        // The test extension echoes what it was sent as the title.
        #expect(page.mangas.map(\.title) == ["page=1&q=naruto&order=0"])
    }

    static let searchFilters: [Filter] = [
        .header(name: "Filters apply together"),
        .select(name: "Order", values: ["Latest", "A-Z", "Rating"], state: 2),
        .sort(name: "Sort", values: ["Title", "Date"], state: SortSelection(index: 1, ascending: false)),
        .separator(name: ""),
        .text(name: "Author", state: "Kishi"),
        .checkbox(name: "Completed only", state: true),
        .group(name: "Genres", children: [
            .tristate(name: "Action", state: .include),
            .tristate(name: "Drama", state: .ignore),
            .tristate(name: "Comedy", state: .exclude),
        ]),
    ]

    @Test("17 search with filters")
    func searchWithFilters() async throws {
        let page = try await withFixture("17-search-with-filters") {
            try await $0.search(source1, page: 1, query: "", filters: Self.searchFilters)
        }
        #expect(page.mangas.map(\.title) == ["page=1&q=&order=2&sort=1d&author=Kishi&completed=1&with=Action&without=Comedy"])
    }

    @Test("18 filters that do not fit the source")
    func searchFilterMismatch() async throws {
        var wrong = Self.searchFilters
        wrong[1] = .text(name: "Order", state: "x")
        let error = try await hostError("18-search-filter-mismatch") {
            try await $0.search(source1, page: 1, query: "", filters: wrong)
        }
        #expect(error.code == .invalidArguments)
        #expect(error.argument == "filters[1]")
    }

    // MARK: Series, chapters, pages

    @Test("19 details and chapters")
    func mangaUpdate() async throws {
        let update = try await withFixture("19-manga-update") {
            try await $0.mangaUpdate(source1, manga: mangaStub("alpha", title: "Alpha", token: "t-alpha"))
        }
        #expect(update.manga.title == "Alpha")
        #expect(update.manga.author == "A. Author")
        #expect(update.manga.genres == ["Action", "Drama"])
        #expect(update.manga.status == .ongoing)
        #expect(update.manga.initialized)
        #expect(update.chapters.map(\.name) == ["Chapter 1", "Chapter 2", "Special"])
        #expect(update.chapters.map(\.chapterNumber) == [1, 2.5, -1])
        // The hook of the extension ran on the second chapter, which had no scanlator.
        #expect(update.chapters.map(\.scanlator) == ["Group A", "prepared", "Group B"])
        #expect(update.chapters[0].dateUpload == 1_700_000_000_000)
        #expect(update.chapters[2].dateUpload == 0)
        #expect(update.chapters[0].memo == .object(["token": .string("c-alpha-1")]))
    }

    @Test("20 blanks in the details are filled from the series that was asked about")
    func mangaUpdateFillsBlanks() async throws {
        let update = try await withFixture("20-manga-update-fills-blanks") {
            try await $0.mangaUpdate(source1, manga: mangaStub("beta", title: "Beta", token: "t-beta"))
        }
        #expect(update.manga.url == "/series/beta")
        #expect(update.manga.title == "Beta")
        #expect(update.manga.thumbnailUrl == "\(Placeholder.base)/covers/beta.png")
        #expect(update.manga.author == "B. Author")
    }

    @Test("21 without its memo the extension's request fails")
    func mangaUpdateWithoutMemo() async throws {
        let error = try await hostError("21-manga-update-without-memo") {
            try await $0.mangaUpdate(source1, manga: mangaStub("alpha", title: "Alpha"))
        }
        #expect(error.code == .http)
        #expect(error.status == 400)
    }

    @Test("22 details only")
    func mangaUpdateDetailsOnly() async throws {
        let update = try await withFixture("22-manga-update-details-only") {
            try await $0.mangaUpdate(source1, manga: mangaStub("gamma", title: "Gamma", token: "t-gamma"), fetchChapters: false)
        }
        #expect(update.manga.description == "Only a description.")
        #expect(update.chapters.isEmpty)
    }

    @Test("23 pages")
    func pages() async throws {
        let pages = try await withFixture("23-pages") {
            try await $0.pages(source1, chapter: chapterStub("alpha-1", token: "c-alpha-1"))
        }
        #expect(pages == [
            Page(index: 0, url: "", imageUrl: "\(Placeholder.base)/img/0.png"),
            Page(index: 1, url: "\(Placeholder.base)/imgpage/1", imageUrl: nil),
            Page(index: 2, url: "", imageUrl: "\(Placeholder.base)/img/2.png"),
        ])
    }

    // MARK: Files

    @Test("24 a page image with its address")
    func pageImage() async throws {
        let destination = URL(fileURLWithPath: "\(Placeholder.dest)/p0.png")
        let file = try await withFixture("24-page-image") {
            try await $0.pageImage(source1, page: Page(index: 0, url: "", imageUrl: "\(Placeholder.base)/img/0.png"), to: destination)
        }
        #expect(file.path == destination.path)
        #expect(file.bytes == 70)
        #expect(file.contentType == "image/png")
        #expect(file.imageUrl == "\(Placeholder.base)/img/0.png")
    }

    @Test("25 a page image whose address the host has to find")
    func pageImageResolves() async throws {
        let file = try await withFixture("25-page-image-resolves-address") {
            try await $0.pageImage(source1, page: Page(index: 1, url: "\(Placeholder.base)/imgpage/1"),
                                   to: URL(fileURLWithPath: "\(Placeholder.dest)/p1.png"))
        }
        #expect(file.imageUrl == "\(Placeholder.base)/img/1.png")
    }

    @Test("26 fetch a cover")
    func fetchURL() async throws {
        let file = try await withFixture("26-fetch-url") {
            try await $0.fetchFile(source1, url: URL(string: "\(Placeholder.base)/covers/alpha.png")!,
                                   to: URL(fileURLWithPath: "\(Placeholder.dest)/cover-alpha.png"))
        }
        #expect(file.bytes == 70)
    }

    @Test("27 only http and https can be fetched")
    func fetchURLBadScheme() async throws {
        let error = try await hostError("27-fetch-url-bad-scheme") {
            try await $0.fetchFile(source1, url: URL(string: "file:///etc/hosts")!, to: URL(fileURLWithPath: "\(Placeholder.dest)/hosts"))
        }
        #expect(error.code == .invalidArguments)
        #expect(error.argument == "url")
    }

    @Test("28 the web address of a series")
    func mangaURL() async throws {
        let url = try await withFixture("28-manga-url") {
            try await $0.webURL(source1, manga: mangaStub("alpha", title: "Alpha", token: "t-alpha"))
        }
        #expect(url.absoluteString == "\(Placeholder.base)/series/alpha?token=t-alpha")
    }

    @Test("29 the web address of a chapter")
    func chapterURL() async throws {
        let url = try await withFixture("29-chapter-url") {
            try await $0.webURL(source1, chapter: chapterStub("alpha-1", token: "c-alpha-1"))
        }
        #expect(url.absoluteString == "\(Placeholder.base)/chapter/alpha-1/pages?token=c-alpha-1")
    }

    // MARK: Failures

    @Test("30 the site is down")
    func http503() async throws {
        let error = try await hostError("30-http-503") {
            try await $0.mangaUpdate(source1, manga: mangaStub("err503", title: "x", token: "t-err503"))
        }
        #expect(error.code == .http)
        #expect(error.status == 503)
    }

    @Test("31 not found")
    func http404() async throws {
        let error = try await hostError("31-http-404") {
            try await $0.mangaUpdate(source1, manga: mangaStub("err404", title: "x", token: "t-err404"))
        }
        #expect(error.code == .http)
        #expect(error.status == 404)
    }

    @Test("32 a Cloudflare check")
    func cloudflare() async throws {
        let error = try await hostError("32-cloudflare") {
            try await $0.mangaUpdate(source1, manga: mangaStub("cloudflare", title: "x", token: "t-cloudflare"))
        }
        #expect(error.code == .cloudflare)
        #expect(error.status == 403)
        #expect(error.url == "\(Placeholder.base)/series/cloudflare?token=t-cloudflare")
    }

    @Test("33 nothing answers")
    func networkConnect() async throws {
        let error = try await hostError("33-network-connect") {
            try await $0.mangaUpdate(source1, manga: mangaStub("dead", title: "x", token: "t-dead"))
        }
        #expect(error.code == .network)
        #expect(error.kind == "connect")
    }

    @Test("34 the extension cannot read the answer")
    func extensionFailed() async throws {
        let error = try await hostError("34-extension-failed") {
            try await $0.mangaUpdate(source1, manga: mangaStub("malformed", title: "x", token: "t-malformed"))
        }
        #expect(error.code == .extensionFailed)
        #expect(error.exception?.hasSuffix("JsonDecodingException") == true)
    }

    // MARK: Housekeeping

    @Test("35 cancelling a call that is not running")
    func cancelUnknown() async throws {
        let answer: JSONValue = try await withFixture("35-cancel-unknown") {
            try await $0.call("host.cancel", JSONValue.object(["target": .string("nothing")]))
        }
        #expect(answer == .object(["cancelled": .bool(false)]))
    }

    @Test("36 unload, 37 the sources are gone, 38 unload again")
    func unload() async throws {
        let first = try await withFixture("36-unload") { try await $0.unload(packageName: "shukan.contracttest") }
        #expect(first)
        let error = try await hostError("37-source-gone-after-unload") { try await $0.popular(source1, page: 1) }
        #expect(error.code == .sourceNotFound)
        let again = try await withFixture("38-unload-again") { try await $0.unload(packageName: "shukan.contracttest") }
        #expect(!again)
    }

    // MARK: Signatures

    @Test("39 an unsigned jar is described without a signing key")
    func inspectUnsigned() async throws {
        let info = try await withFixture("39-inspect-unsigned") { try await $0.inspect(jar: URL(fileURLWithPath: "\(Placeholder.data)/unsigned.jar")) }
        #expect(info.packageName == "shukan.contracttest")
        #expect(info.versionCode == 100)
        #expect(info.signingKey == nil)
    }

    @Test("40 a jar changed after signing is invalid")
    func inspectAltered() async throws {
        let error = try await hostError("40-inspect-altered") { try await $0.inspect(jar: URL(fileURLWithPath: "\(Placeholder.data)/altered.jar")) }
        #expect(error.code == .extensionInvalid)
    }

    @Test("41 a jar with an entry added after signing is invalid")
    func inspectExtraEntry() async throws {
        let error = try await hostError("41-inspect-extra-entry") { try await $0.inspect(jar: URL(fileURLWithPath: "\(Placeholder.data)/extra-entry.jar")) }
        #expect(error.code == .extensionInvalid)
    }

    // MARK: Source preferences

    @Test("42 load for preferences")
    func loadForPreferences() async throws {
        let loaded = try await withFixture("42-load-for-preferences") { try await $0.load(jar: jar) }
        #expect(loaded.sources.map(\.id) == [source1, source2])
    }

    @Test("43 preferences")
    func preferences() async throws {
        let prefs = try await withFixture("43-preferences") { try await $0.preferences(source2) }
        #expect(prefs == [
            SourcePreference(
                key: "server_url", title: "Server URL", summary: "Not set",
                kind: .text(value: "", dialogTitle: "Server URL", dialogMessage: "Include http:// or https://")
            ),
            SourcePreference(
                key: "high_quality", title: "High quality images", summary: "Original",
                kind: .switch(value: true)
            ),
            SourcePreference(
                key: "show_extras", title: "Show extras",
                kind: .checkbox(value: false)
            ),
            SourcePreference(
                key: "mirror", title: "Mirror", summary: "Current: Auto",
                kind: .list(entries: ["Auto", "EU", "US"], entryValues: ["auto", "eu", "us"],
                            value: "auto", dialogTitle: "Select mirror", dialogMessage: nil)
            ),
            SourcePreference(
                key: "languages", title: "Languages",
                kind: .multiSelect(entries: ["English", "Japanese", "French"], entryValues: ["en", "ja", "fr"],
                                   value: ["en"], dialogTitle: "Languages", dialogMessage: nil)
            ),
            SourcePreference(title: "Advanced", kind: .info),
            SourcePreference(key: "about_note", title: "Note", summary: "Self-hosted settings", kind: .info),
        ])
    }

    @Test("44 preferences on a non-configurable source")
    func preferencesUnsupported() async throws {
        let error = try await hostError("44-preferences-unsupported") { try await $0.preferences(source1) }
        #expect(error.code == .unsupported)
    }

    @Test("45 set switch preference")
    func setPreferenceSwitch() async throws {
        let update = try await withFixture("45-set-preference-switch") {
            try await $0.setPreference(source2, key: "high_quality", value: .bool(false))
        }
        #expect(update.accepted)
        let pref = try #require(update.preferences.first { $0.key == "high_quality" })
        #expect(pref.summary == "Compressed")
        #expect(pref.kind == .switch(value: false))
    }

    @Test("46 set text preference")
    func setPreferenceText() async throws {
        let update = try await withFixture("46-set-preference-text") {
            try await $0.setPreference(source2, key: "server_url", value: .string("https://comics.example.org"))
        }
        #expect(update.accepted)
        let pref = try #require(update.preferences.first { $0.key == "server_url" })
        #expect(pref.summary == "https://comics.example.org")
        #expect(pref.kind == .text(value: "https://comics.example.org", dialogTitle: "Server URL", dialogMessage: "Include http:// or https://"))
    }

    @Test("47 set list preference")
    func setPreferenceList() async throws {
        let update = try await withFixture("47-set-preference-list") {
            try await $0.setPreference(source2, key: "mirror", value: .string("eu"))
        }
        #expect(update.accepted)
        let pref = try #require(update.preferences.first { $0.key == "mirror" })
        #expect(pref.summary == "Current: EU")
        #expect(pref.kind == .list(entries: ["Auto", "EU", "US"], entryValues: ["auto", "eu", "us"],
                                   value: "eu", dialogTitle: "Select mirror", dialogMessage: nil))
    }

    @Test("48 set multi-select preference")
    func setPreferenceMultiSelect() async throws {
        let update = try await withFixture("48-set-preference-multi-select") {
            try await $0.setPreference(source2, key: "languages", value: .stringSet(["en", "ja"]))
        }
        #expect(update.accepted)
        let pref = try #require(update.preferences.first { $0.key == "languages" })
        #expect(pref.kind == .multiSelect(entries: ["English", "Japanese", "French"], entryValues: ["en", "ja", "fr"],
                                          value: ["en", "ja"], dialogTitle: "Languages", dialogMessage: nil))
    }

    @Test("49 change listener veto")
    func setPreferenceVetoed() async throws {
        let update = try await withFixture("49-set-preference-vetoed") {
            try await $0.setPreference(source2, key: "server_url", value: .string("ftp://bad.example"))
        }
        #expect(!update.accepted)
        let pref = try #require(update.preferences.first { $0.key == "server_url" })
        #expect(pref.summary == "https://comics.example.org")
    }

    @Test("50 unknown preference key")
    func setPreferenceUnknownKey() async throws {
        let error = try await hostError("50-set-preference-unknown-key") {
            try await $0.setPreference(source2, key: "no_such_key", value: .string("x"))
        }
        #expect(error.code == .invalidArguments)
        #expect(error.argument == "key")
    }

    @Test("51 wrong preference value type")
    func setPreferenceWrongType() async throws {
        let error = try await hostError("51-set-preference-wrong-type") {
            try await $0.setPreference(source2, key: "high_quality", value: .string("yes"))
        }
        #expect(error.code == .invalidArguments)
        #expect(error.argument == "value")
    }

    @Test("every fixture has a test above")
    func everyFixtureIsCovered() {
        let covered = (0...51).map { String(format: "%02d-", $0) }
        let names = Fixtures.all
        #expect(names.count == covered.count, "fixtures: \(names.count), prefixes covered: \(covered.count)")
        for (name, prefix) in zip(names, covered) {
            #expect(name.hasPrefix(prefix), "fixture \(name) is out of sequence")
        }
    }
}
