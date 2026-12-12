// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanExtensions

@Suite struct CatalogTests {
    let repo = URL(string: "https://example.org/index.json")!
    let english = Locale(identifier: "en_US")

    func names(_ sections: [CatalogSection]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: sections.map { ($0.language, $0.entries.map(\.item.name)) })
    }

    @Test func adultExtensionsAreHiddenUnlessShown() throws {
        let index = try Resource.index()
        let all: Set = ["en", "ja", "pt", "all"]
        let hidden = Catalog.sections([(repo, index)], filter: CatalogFilter(languages: all, showAdult: false), locale: english)
        #expect(names(hidden)["en"] == ["Example Comics", "Only Android", "Zebra Manga"])

        let shown = Catalog.sections([(repo, index)], filter: CatalogFilter(languages: all, showAdult: true), locale: english)
        #expect(names(shown)["en"] == ["After Dark", "Example Comics", "Mixed Bag", "Only Android", "Strange Label", "Zebra Manga"])
    }

    @Test func onlySwitchedOnLanguages() throws {
        let sections = Catalog.sections([(repo, try Resource.index())],
                                        filter: CatalogFilter(languages: ["ja", "all"], showAdult: false), locale: english)
        #expect(sections.map(\.language) == ["all", "ja"])
    }

    @Test func sectionOrderIsMultipleThenByLanguageName() throws {
        let sections = Catalog.sections([(repo, try Resource.index())],
                                        filter: CatalogFilter(languages: ["en", "ja", "pt", "all"], showAdult: false),
                                        locale: english)
        #expect(sections.map(\.language) == ["all", "en", "ja", "pt"])   // English, Japanese, Portuguese
    }

    @Test func nameFilterMatchesNameOrPackageIgnoringCaseAndAccents() throws {
        let index = try Resource.index()
        func matches(_ text: String) -> [String] {
            Catalog.sections([(repo, index)], filter: CatalogFilter(languages: ["en", "ja", "pt", "all"], showAdult: false, text: text),
                             locale: english).flatMap { $0.entries.map(\.item.name) }
        }
        #expect(matches("zebra") == ["Zebra Manga"])
        #expect(matches("eto") == ["Ēto Yomu"])
        #expect(matches("ja.eto") == ["Ēto Yomu"])         // package name
        #expect(matches("  ").count == 6)
        #expect(matches("nothing like this").isEmpty)
    }

    @Test func twoReposOfferingTheSameExtensionGiveTwoEntries() throws {
        let index = try Resource.index()
        let other = URL(string: "https://mirror.example.org/index.json")!
        let sections = Catalog.sections([(repo, index), (other, index)],
                                        filter: CatalogFilter(languages: ["ja"], showAdult: false), locale: english)
        #expect(sections.first?.entries.map(\.repo) == [repo, other])
        #expect(Set(sections.first?.entries.map(\.id) ?? []).count == 2)
    }

    @Test func languageListCountsRespectTheAdultSetting() throws {
        let index = try Resource.index()
        let safe = Catalog.languages([(repo, index)], showAdult: false, locale: english)
        #expect(safe.map(\.code) == ["all", "en", "ja", "pt"])
        #expect(safe.first { $0.code == "en" }?.count == 3)
        #expect(Catalog.languages([(repo, index)], showAdult: true, locale: english).first { $0.code == "en" }?.count == 6)
    }

    @Test func languagesWithOnlyHiddenExtensionsAreLeftOut() throws {
        var index = try Resource.index()
        index.extensions = index.extensions.filter { $0.name != "Ēto Yomu" }
            + [index.extensions.first { $0.name == "After Dark" }!].map { var item = $0; item.language = "ja"; return item }
        #expect(!Catalog.languages([(repo, index)], showAdult: false, locale: english).map(\.code).contains("ja"))
        #expect(Catalog.languages([(repo, index)], showAdult: true, locale: english).first { $0.code == "ja" }?.count == 1)
    }

    @Test func defaultLanguagesAreTheDevicesPlusMultiple() {
        #expect(Languages.defaults(preferred: ["en-GB", "pt-BR", "ja"]) == ["en", "pt", "ja", "all"])
        #expect(Languages.defaults(preferred: []) == ["all"])
        #expect(Languages.displayName("all") == nil)
        #expect(Languages.displayName("ja", locale: Locale(identifier: "en_US")) == "Japanese")
    }
}
