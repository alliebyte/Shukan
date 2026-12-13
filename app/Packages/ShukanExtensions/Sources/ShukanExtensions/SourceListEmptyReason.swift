// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Why Browse has no source to list, for its empty state. Pure logic, so the precedence can be
/// tested without a screen: sources hidden by the language filter are loaded and can be
/// switched back on, so that explanation wins over adult content being hidden (those
/// extensions are not loaded at all) whenever both apply.
public enum SourceListEmptyReason: Equatable, Sendable {
    case noInstalledExtensions
    case loading
    /// Loaded sources exist, but every one is in a switched-off language.
    case languagesHidden
    /// Installed extensions have adult content, which the adult-content setting hides.
    case adultContentHidden
    /// Installed extensions offered no sources.
    case noSourcesOffered

    public static func resolve(installedCount: Int, isLoading: Bool, showAdult: Bool,
                               hasAdultInstalled: Bool, hiddenByLanguageCount: Int) -> SourceListEmptyReason {
        if installedCount == 0 { return .noInstalledExtensions }
        if isLoading { return .loading }
        if hiddenByLanguageCount > 0 { return .languagesHidden }
        if !showAdult, hasAdultInstalled { return .adultContentHidden }
        return .noSourcesOffered
    }
}
