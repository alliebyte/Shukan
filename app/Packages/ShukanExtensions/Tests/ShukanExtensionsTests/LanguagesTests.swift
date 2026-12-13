// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanExtensions

@Suite struct LanguagesTests {
    let english = Locale(identifier: "en_US")

    @Test func sourceDefaultsAlwaysIncludeEnglishJapaneseSystemAndMultiple() {
        #expect(Languages.sourceDefaults(preferred: ["fr-FR", "pt-BR"]) == ["en", "ja", "fr", "pt", "all"])
        #expect(Languages.sourceDefaults(preferred: []) == ["en", "ja", "all"])
        #expect(Languages.sourceDefaults(preferred: ["en-GB", "ja-JP"]) == ["en", "ja", "all"])
    }

    @Test func normalizedCodesKeepOnlyTheLanguageAndUnifyMultipleSpellings() {
        #expect(Languages.normalized("pt-BR") == "pt")
        #expect(Languages.normalized("en-GB") == "en")
        #expect(Languages.normalized("zh-Hans") == "zh")
        #expect(Languages.normalized("all") == "all")
        #expect(Languages.normalized("multi") == "all")
        #expect(Languages.normalized("MULTI") == "all")
        #expect(Languages.normalized(" fr ") == "fr")
        #expect(Languages.normalized("") == "")
        #expect(Languages.isMultiple("all"))
        #expect(Languages.isMultiple("multi"))
        #expect(!Languages.isMultiple("en"))
        #expect(Languages.displayName("multi") == nil)
    }

    @Test func sourceFilteringFollowsTheSwitchedOnLanguages() {
        let enabled = Languages.sourceDefaults(preferred: ["fr-FR"])
        #expect(Languages.allowsSource(language: "en", enabled: enabled))
        #expect(Languages.allowsSource(language: "ja", enabled: enabled))
        #expect(Languages.allowsSource(language: "fr", enabled: enabled))
        #expect(!Languages.allowsSource(language: "es", enabled: enabled))
        #expect(!Languages.allowsSource(language: "pt-BR", enabled: enabled))
        #expect(Languages.allowsSource(language: "all", enabled: enabled))
        #expect(Languages.allowsSource(language: "multi", enabled: enabled))
        #expect(Languages.allowsSource(language: "", enabled: enabled))
    }

    @Test func sourceFilteringCanonicalizesBothSides() {
        // A source in a regional spelling shows when its base language is on.
        #expect(Languages.allowsSource(language: "pt-BR", enabled: ["pt"]))
        // A stored regional spelling still matches sources in the base language.
        #expect(Languages.allowsSource(language: "pt", enabled: ["pt-BR"]))
        // The two multi-language spellings are one switch.
        #expect(Languages.allowsSource(language: "multi", enabled: ["all"]))
        #expect(Languages.allowsSource(language: "all", enabled: ["multi"]))
        #expect(!Languages.allowsSource(language: "all", enabled: ["en", "ja"]))
        #expect(!Languages.allowsSource(language: "multi", enabled: ["en", "ja"]))
    }

    @Test func sourceLanguageListCountsCanonicalCodesMultipleFirst() {
        let list = Languages.sourceLanguages(from: ["es", "en", "pt-BR", "pt", "multi", "all", "", "ja"], locale: english)
        #expect(list.map(\.code) == ["all", "en", "ja", "pt", "es"])   // Multiple, English, Japanese, Portuguese, Spanish
        #expect(list.first { $0.code == "all" }?.count == 2)
        #expect(list.first { $0.code == "pt" }?.count == 2)
        #expect(list.first { $0.code == "en" }?.count == 1)
        #expect(Languages.sourceLanguages(from: [], locale: english).isEmpty)
        #expect(Languages.sourceLanguages(from: [""], locale: english).isEmpty)
    }
}
