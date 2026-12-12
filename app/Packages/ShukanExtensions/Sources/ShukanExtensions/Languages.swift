// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Language codes as the extension catalogue uses them.
public enum Languages {
    /// Extensions whose sources cover several languages (`…extension.all.<name>`).
    public static let multiple = "all"

    /// The languages switched on before the user changes anything: the device's preferred
    /// languages (language part only, so `pt-BR` gives `pt`) plus multi-language extensions.
    public static func defaults(preferred: [String] = Locale.preferredLanguages) -> Set<String> {
        var codes: Set<String> = [multiple]
        for identifier in preferred {
            if let code = Locale(identifier: identifier).language.languageCode?.identifier {
                codes.insert(code)
            }
        }
        return codes
    }

    /// The language's name in the user's language, or the code itself if the system has none.
    /// Multi-language extensions are named by the caller (`nil` here), since that text is the app's.
    public static func displayName(_ code: String, locale: Locale = .current) -> String? {
        if code == multiple { return nil }
        return locale.localizedString(forLanguageCode: code) ?? code
    }
}
