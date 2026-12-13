// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Language codes as the extension catalogue uses them.
public enum Languages {
    /// Extensions whose sources cover several languages (`…extension.all.<name>`).
    public static let multiple = "all"

    /// How some extensions spell a source covering several languages, where the catalogue
    /// writes `all`. Both spellings are the same switched-on language (`all`).
    public static let multi = "multi"

    /// The languages switched on before the user changes anything: the device's preferred
    /// languages (language part only, so `pt-BR` gives `pt`) plus multi-language extensions.
    public static func defaults(preferred: [String] = Locale.preferredLanguages) -> Set<String> {
        var codes: Set<String> = [multiple]
        for identifier in preferred {
            let code = normalized(identifier)
            if !code.isEmpty { codes.insert(code) }
        }
        return codes
    }

    /// The languages switched on for installed sources before the user changes anything:
    /// English and Japanese always, plus the device's preferred languages and
    /// multi-language sources. A multi-language extension installs one source per language,
    /// so without this its sources in other languages would fill Browse.
    public static func sourceDefaults(preferred: [String] = Locale.preferredLanguages) -> Set<String> {
        defaults(preferred: preferred).union(["en", "ja"])
    }

    /// Whether the code marks a source or extension covering several languages (`all`/`multi`).
    public static func isMultiple(_ code: String) -> Bool {
        switch code.trimmingCharacters(in: .whitespaces).lowercased() {
        case multiple, multi: true
        default: false
        }
    }

    /// The canonical code a language is switched on by: the language part only, so `pt-BR`
    /// and `pt` are both `pt`, and both multi-language spellings are `all`. Empty stays empty.
    public static func normalized(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "" }
        if isMultiple(trimmed) { return multiple }
        return Locale(identifier: trimmed).language.languageCode?.identifier ?? trimmed.lowercased()
    }

    /// Whether an installed source in `language` is shown for the switched-on `enabled`
    /// languages. Both sides are canonicalized, so a stored `pt-BR` or `multi` still matches.
    /// A source with no language is always shown: it cannot be told apart by language.
    public static func allowsSource(language: String, enabled: Set<String>) -> Bool {
        let code = normalized(language)
        guard !code.isEmpty else { return true }
        return enabled.contains(code) || Set(enabled.map(normalized)).contains(code)
    }

    /// Every canonical language in `languages` (one entry per source) with how many sources
    /// are in it, multi-language first then by the language's name; for the sources' Languages
    /// page, which lists hidden languages too so they can be switched back on.
    public static func sourceLanguages(from languages: [String], locale: Locale = .current) -> [(code: String, count: Int)] {
        var counts: [String: Int] = [:]
        for language in languages {
            let code = normalized(language)
            guard !code.isEmpty else { continue }
            counts[code, default: 0] += 1
        }
        return counts
            .map { (code: $0.key, count: $0.value) }
            .sorted { orderKey($0.code, locale) < orderKey($1.code, locale) }
    }

    /// The language's name in the user's language, or the code itself if the system has none.
    /// Multi-language extensions are named by the caller (`nil` here), since that text is the app's.
    public static func displayName(_ code: String, locale: Locale = .current) -> String? {
        if isMultiple(code) { return nil }
        return locale.localizedString(forLanguageCode: code) ?? code
    }

    private static func orderKey(_ code: String, _ locale: Locale) -> String {
        guard let name = displayName(code, locale: locale) else { return "" }
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
    }
}
