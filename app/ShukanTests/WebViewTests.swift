// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
import WebKit
@testable import Shukan

@MainActor @Suite(.timeLimit(.minutes(1)))
struct WebViewTests {
    /// As `JSON.stringify` writes them, which is what Android hands to an extension.
    @Test(arguments: [
        ("0 / 0", "null"),
        ("[1, -1 / 0, 'a']", #"[1,null,"a"]"#),
        ("new Date(0)", #""1970-01-01T00:00:00.000Z""#),
        ("({ n: 0 / 0 })", #"{"n":null}"#),
        ("1 > 0", "true"),
        ("'a/\"b\"'", #""a\/\"b\"""#),
    ])
    func scriptResultsAreJSON(script: String, json: String) async throws {
        let result = try await WKWebView().evaluateJavaScript(script)
        #expect(HostWebView.encode(result) == json)
    }
}
