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

    @Test func aLinkToANewWindowOpensInTheSameOne() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "first.html")
        try Data(#"<title>First</title><a target="_blank" href="login.html">Log in</a>"#.utf8).write(to: first)
        try Data("<title>Login</title>".utf8).write(to: folder.appending(path: "login.html"))

        let browser = SiteBrowser()
        func wait(for title: String) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while browser.title != title, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            #expect(browser.title == title)
        }
        browser.webView.loadFileURL(first, allowingReadAccessTo: folder)
        try await wait(for: "First")
        _ = try await browser.webView.evaluateJavaScript("document.querySelector('a').click()")
        try await wait(for: "Login")
    }
}
