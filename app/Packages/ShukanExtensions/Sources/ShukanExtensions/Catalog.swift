// SPDX-License-Identifier: MPL-2.0

import Foundation

/// What the Extensions screen shows: switched-on languages, adult content or not, a name filter.
public struct CatalogFilter: Hashable, Sendable {
    public var languages: Set<String>
    public var showAdult: Bool
    public var text: String

    public init(languages: Set<String>, showAdult: Bool, text: String = "") {
        self.languages = languages
        self.showAdult = showAdult
        self.text = text
    }

    public func allows(_ item: CatalogExtension) -> Bool {
        guard showAdult || !item.contentWarning.isAdult else { return false }
        guard languages.contains(item.language) else { return false }
        let needle = text.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return item.name.localizedStandardContains(needle)
            || item.packageName.localizedStandardContains(needle)
    }
}

/// One extension offered by one repository.
public struct CatalogEntry: Hashable, Sendable, Identifiable {
    public var id: String { repo.absoluteString + "\n" + item.packageName }
    public var repo: URL
    public var item: CatalogExtension

    public init(repo: URL, item: CatalogExtension) {
        self.repo = repo
        self.item = item
    }
}

/// The extensions of one language.
public struct CatalogSection: Hashable, Sendable, Identifiable {
    public var id: String { language }
    public var language: String
    public var entries: [CatalogEntry]
}

public enum Catalog {
    /// Every extension of every repo that passes `filter`, one section per language: multi-language
    /// extensions first, then by the language's name; entries by name inside a section.
    public static func sections(_ indexes: [(repo: URL, index: RepoIndex)], filter: CatalogFilter,
                                locale: Locale = .current) -> [CatalogSection] {
        var byLanguage: [String: [CatalogEntry]] = [:]
        for (repo, index) in indexes {
            for item in index.extensions where filter.allows(item) {
                byLanguage[item.language, default: []].append(CatalogEntry(repo: repo, item: item))
            }
        }
        return byLanguage
            .map { language, entries in
                CatalogSection(language: language, entries: entries.sorted {
                    $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending
                })
            }
            .sorted { orderKey($0.language, locale) < orderKey($1.language, locale) }
    }

    /// Every language the repos offer, ordered as the sections are; for the Languages page. Counts
    /// respect the adult-content setting, and a language whose extensions are all hidden is left out.
    public static func languages(_ indexes: [(repo: URL, index: RepoIndex)], showAdult: Bool,
                                 locale: Locale = .current) -> [(code: String, count: Int)] {
        var counts: [String: Int] = [:]
        for (_, index) in indexes {
            for item in index.extensions {
                counts[item.language, default: 0] += (showAdult || !item.contentWarning.isAdult) ? 1 : 0
            }
        }
        return counts.filter { $0.value > 0 }
            .map { (code: $0.key, count: $0.value) }
            .sorted { orderKey($0.code, locale) < orderKey($1.code, locale) }
    }

    private static func orderKey(_ code: String, _ locale: Locale) -> String {
        guard let name = Languages.displayName(code, locale: locale) else { return "" }
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
    }
}
