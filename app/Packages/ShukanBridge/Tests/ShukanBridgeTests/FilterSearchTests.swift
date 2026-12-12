// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

@Suite("Filter search matching")
struct FilterSearchTests {
    private let tree: [Filter] = [
        .header(name: "Tags and more"),
        .group(name: "Genres", children: [
            .tristate(name: "Café Society", state: .ignore),
            .group(name: "Mood", children: [
                .tristate(name: "Cozy", state: .include),
                .checkbox(name: "Completed", state: false),
            ]),
        ]),
        .separator(name: ""),
        .select(name: "Order", values: ["Latest", "A-Z"], state: 0),
    ]

    @Test("an empty query matches everything")
    func emptyQuery() {
        #expect(tree.allSatisfy { $0.matchesFilterSearch("") })
        #expect(tree.allSatisfy { $0.matchesFilterSearch("   ") })
    }

    @Test("matching ignores case and diacritics")
    func caseAndDiacritics() {
        #expect(tree[1].matchesFilterSearch("cafe"))
        #expect(tree[1].matchesFilterSearch("CAFÉ"))
        #expect(tree[1].matchesFilterSearch("  Cafe  "))
        #expect(!tree[1].matchesFilterSearch("cafes"))
    }

    @Test("a group matches through a descendant, at any depth")
    func recursiveGroups() {
        #expect(tree[1].matchesFilterSearch("cozy"))
        #expect(tree[1].matchesFilterSearch("completed"))
        #expect(tree[1].matchesFilterSearch("genres"))
        #expect(tree[1].matchesFilterSearch("mood"))
        #expect(!tree[1].matchesFilterSearch("order"))
    }

    @Test("non-group filters match on their own name, not on their values")
    func plainFilters() {
        #expect(tree[0].matchesFilterSearch("tags"))
        #expect(tree[3].matchesFilterSearch("order"))
        #expect(!tree[3].matchesFilterSearch("latest"))
    }

    @Test("separators never match a search on their own")
    func separatorsDoNotMatch() {
        #expect(!tree[2].matchesFilterSearch("tags"))
        #expect(!Filter.separator(name: "Tags").matchesFilterSearch("tags"))
    }
}
