//
//  SiteBrowserView.swift
//  Shukan
//
//  A source's website in a sheet, to log in or to pass a check by hand (Mihon's "Open in WebView").
//  The page opens with the extensions' cookies for it, and whatever cookies WebKit holds go back to
//  the host after every finished page and when the sheet closes, so a login made here is used by the
//  extension's requests and kept across launches (the host keeps its jar on disk).
//

import ShukanBridge
import SwiftUI
import WebKit

struct SiteBrowserView: View {
    let url: URL
    /// Called after the cookies went back to the host, as the sheet closes.
    var onClose: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var browser = SiteBrowser()

    var body: some View {
        NavigationStack {
            SiteWebView(browser: browser)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    if browser.progress < 1 {
                        ProgressView(value: browser.progress)
                            .progressViewStyle(.linear)
                    }
                }
                .navigationTitle(browser.title.isEmpty ? (url.host ?? "") : browser.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            Task {
                                await browser.sendCookies()
                                dismiss()
                                onClose()
                            }
                        }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Back", systemImage: "chevron.backward") { browser.webView.goBack() }
                            .disabled(!browser.canGoBack)
                        Button("Forward", systemImage: "chevron.forward") { browser.webView.goForward() }
                            .disabled(!browser.canGoForward)
                        Spacer()
                        Button("Reload", systemImage: "arrow.clockwise") { browser.webView.reload() }
                    }
                }
        }
        .interactiveDismissDisabled()
        .task { await browser.open(url) }
    }
}

@MainActor @Observable
final class SiteBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    private(set) var title = ""
    private(set) var progress = 0.0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = WebBridge.safariApplicationName
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observations = [
            webView.observe(\.estimatedProgress) { [weak self] view, _ in
                let value = view.estimatedProgress
                MainActor.assumeIsolated { self?.progress = value }
            },
            webView.observe(\.title) { [weak self] view, _ in
                let value = view.title ?? ""
                MainActor.assumeIsolated { self?.title = value }
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in
                let value = view.canGoBack
                MainActor.assumeIsolated { self?.canGoBack = value }
            },
            webView.observe(\.canGoForward) { [weak self] view, _ in
                let value = view.canGoForward
                MainActor.assumeIsolated { self?.canGoForward = value }
            },
        ]
    }

    /// Copies the host's cookies for `url` into WebKit, then loads it.
    func open(_ url: URL) async {
        if let service = await HostRuntime.shared.running(),
           let cookies = try? await service.cookies(for: url) {
            let store = webView.configuration.websiteDataStore.httpCookieStore
            for cookie in cookies {
                if let made = WebCookieJSON.cookie(Self.json(cookie)) {
                    await store.setCookie(made)
                }
            }
        }
        webView.load(URLRequest(url: url))
    }

    /// Hands WebKit's cookies, with WebKit's User-Agent, to the host's jar.
    func sendCookies() async {
        guard let service = await HostRuntime.shared.running() else { return }
        let all = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let cookies = all.map { HostCookie(WebCookieJSON.json($0)) }.compactMap { $0 }
        let userAgent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String
        _ = try? await service.setCookies(cookies, userAgent: userAgent)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await sendCookies() }
    }

    /// A link or script that asks for a new window (many logins do) goes on in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let scheme = navigationAction.request.url?.scheme, scheme != "about" {
            webView.load(navigationAction.request)
        }
        return nil
    }

    private static func json(_ cookie: HostCookie) -> [String: Any] {
        var json: [String: Any] = [
            "name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path,
            "hostOnly": cookie.hostOnly, "secure": cookie.secure, "httpOnly": cookie.httpOnly,
        ]
        if let expires = cookie.expiresAt { json["expiresAt"] = NSNumber(value: expires) }
        return json
    }
}

private extension HostCookie {
    init?(_ json: [String: Any]) {
        guard let name = json["name"] as? String, let value = json["value"] as? String,
              let domain = json["domain"] as? String else { return nil }
        self.init(name: name, value: value, domain: domain, path: json["path"] as? String ?? "/",
                  hostOnly: json["hostOnly"] as? Bool ?? true, secure: json["secure"] as? Bool ?? false,
                  httpOnly: json["httpOnly"] as? Bool ?? false, expiresAt: (json["expiresAt"] as? NSNumber)?.int64Value)
    }
}

private struct SiteWebView: UIViewRepresentable {
    let browser: SiteBrowser

    func makeUIView(context: Context) -> WKWebView { browser.webView }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
