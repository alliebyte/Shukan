// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanExtensions

@Suite struct SourceListEmptyReasonTests {
    func reason(installed: Int = 1, loading: Bool = false, showAdult: Bool = false,
                adult: Bool = false, hiddenByLanguage: Int = 0) -> SourceListEmptyReason {
        SourceListEmptyReason.resolve(installedCount: installed, isLoading: loading, showAdult: showAdult,
                                      hasAdultInstalled: adult, hiddenByLanguageCount: hiddenByLanguage)
    }

    /// Regression: a safe extension whose sources are all in switched-off languages, alongside
    /// a hidden adult extension, must offer the Languages remedy, not the adult-content one.
    @Test func languagesHiddenWinsOverHiddenAdultContent() {
        #expect(reason(installed: 2, adult: true, hiddenByLanguage: 3) == .languagesHidden)
        #expect(reason(adult: true, hiddenByLanguage: 1) == .languagesHidden)
    }

    @Test func adultContentIsExplainedWhenNothingIsHiddenByLanguage() {
        #expect(reason(adult: true) == .adultContentHidden)
        #expect(reason(showAdult: true, adult: true) == .noSourcesOffered)
        #expect(reason() == .noSourcesOffered)
    }

    @Test func nothingInstalledAndLoadingComeFirst() {
        #expect(reason(installed: 0, loading: true, adult: true, hiddenByLanguage: 2) == .noInstalledExtensions)
        #expect(reason(loading: true, adult: true, hiddenByLanguage: 2) == .loading)
    }
}
