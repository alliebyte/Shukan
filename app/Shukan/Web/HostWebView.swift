//
//  HostWebView.swift
//  Shukan
//
//  The WebKit view behind one `android.webkit.WebView` an extension created (`view.*` messages).
//  It is never shown: it lives hidden in the window like the Cloudflare solver's. Cookies come from
//  the host with each load and go back with each finished load; calls from the page into the
//  extension's JavaScript interfaces and console output go to the host as messages. WebKit cannot
//  answer a page's requests from Java, so `shouldInterceptRequest` has no counterpart here.
//

import UIKit
import WebKit

@MainActor
final class HostWebView: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKHTTPCookieStoreObserver {
    let target: Int64
    let webView: WKWebView

    private var javaScriptEnabled = false
    private var interfaces: [String: [String]] = [:]
    private var pendingDecisions: [Int64: (WKNavigationActionPolicy) -> Void] = [:]
    private var nextDecision: Int64 = 0
    /// The next main-frame navigation is one the extension started (loadUrl), which Android does not
    /// ask shouldOverrideUrlLoading about.
    private var ownNavigation = false
    private var blockNetwork = false
    /// Loads wait for their cookies and for a blocking rule being installed; a stop, a newer load or
    /// destroy makes a waiting one stale (each load takes the next number).
    private var navigation = 0
    private var installingRules = false
    private var afterRules: [() -> Void] = []
    private var progressObservation: NSKeyValueObservation?
    private var lastProgress = -1

    private static let handlerName = "shukanBridge"

    init(target: Int64) {
        self.target = target
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = WebBridge.safariApplicationName
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        super.init()
        configuration.userContentController.add(WeakScriptHandler(self), name: Self.handlerName)
        webView.navigationDelegate = self
        installScripts()
        configuration.websiteDataStore.httpCookieStore.add(self)
        WebBridge.hide(webView)
        progressObservation = webView.observe(\.estimatedProgress) { [weak self] view, _ in
            let value = Int(view.estimatedProgress * 100)
            MainActor.assumeIsolated { self?.progressChanged(value) }
        }
    }

    // MARK: Messages from the host

    func apply(settings: [String: Any]) {
        webView.customUserAgent = settings["userAgent"] as? String
        javaScriptEnabled = (settings["javaScript"] as? Bool) ?? false
        let block = (settings["blockNetworkLoads"] as? Bool) ?? false
        if block != blockNetwork {
            blockNetwork = block
            installingRules = true
            Self.blockingRules { [weak self] rules in
                guard let self else { return }
                if let rules {
                    let controller = self.webView.configuration.userContentController
                    if self.blockNetwork { controller.add(rules) } else { controller.remove(rules) }
                }
                self.installingRules = false
                let waiting = self.afterRules
                self.afterRules = []
                waiting.forEach { $0() }
            }
        }
    }

    func load(_ message: [String: Any]) {
        guard let text = message["url"] as? String, let url = URL(string: text) else {
            post("view.error", ["url": message["url"] as? String ?? "", "code": -12, "description": "Bad URL", "mainFrame": true])
            return
        }
        var request = URLRequest(url: url)
        for (name, value) in (message["headers"] as? [String: String]) ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        navigate(message) { [weak self] in
            self?.ownNavigation = true
            self?.webView.load(request)
        }
    }

    func loadData(_ message: [String: Any]) {
        let data = message["data"] as? String ?? ""
        let mimeType = message["mimeType"] as? String ?? "text/html"
        let encoding = message["encoding"] as? String ?? "UTF-8"
        let base = (message["baseUrl"] as? String).flatMap(URL.init(string:))
        navigate(message) { [weak self] in
            guard let self else { return }
            self.ownNavigation = true
            if mimeType.lowercased().hasPrefix("text/html") {
                self.webView.loadHTMLString(data, baseURL: base)
            } else {
                self.webView.load(Data(data.utf8), mimeType: mimeType, characterEncodingName: encoding,
                                  baseURL: base ?? URL(string: "about:blank")!)
            }
        }
    }

    /// Starts a load once its cookies are in WebKit's store and the blocking rule asked for is in place,
    /// unless a stop, a newer load or destroy came first.
    private func navigate(_ message: [String: Any], _ start: @escaping () -> Void) {
        navigation += 1
        let number = navigation
        withCookies(message) { [weak self] in
            guard let self, self.navigation == number else { return }
            if self.installingRules {
                self.afterRules.append { [weak self] in
                    if self?.navigation == number { start() }
                }
            } else {
                start()
            }
        }
    }

    func stop() {
        navigation += 1
        webView.stopLoading()
    }

    func evaluate(_ message: [String: Any]) {
        let callback = (message["callback"] as? NSNumber)?.int64Value ?? 0
        let script = message["script"] as? String ?? ""
        webView.evaluateJavaScript(script) { [weak self] result, error in
            let value = error == nil ? Self.encode(result) : "null"
            MainActor.assumeIsolated {
                self?.post("view.evalResult", ["callback": callback, "value": value])
            }
        }
    }

    func addInterface(_ message: [String: Any]) {
        guard let name = message["name"] as? String else { return }
        interfaces[name] = message["methods"] as? [String] ?? []
        installScripts()
        // Android makes the object visible from the next load; defining it now as well does no harm.
        webView.evaluateJavaScript(Self.interfaceScript(name: name, methods: interfaces[name] ?? []))
    }

    func removeInterface(_ message: [String: Any]) {
        guard let name = message["name"] as? String else { return }
        interfaces[name] = nil
        installScripts()
    }

    func decide(_ message: [String: Any]) {
        guard let request = (message["request"] as? NSNumber)?.int64Value,
              let handler = pendingDecisions.removeValue(forKey: request) else { return }
        handler((message["allow"] as? Bool) == false ? .cancel : .allow)
    }

    func destroy() {
        for handler in pendingDecisions.values { handler(.cancel) }
        pendingDecisions.removeAll()
        navigation += 1
        afterRules = []
        progressObservation = nil
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        webView.configuration.userContentController.removeAllUserScripts()
        webView.removeFromSuperview()
    }

    // MARK: WebKit

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.allowsContentJavaScript = javaScriptEnabled
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard mainFrame, let url = navigationAction.request.url, !ownNavigation,
              url.scheme == "http" || url.scheme == "https" else {
            if mainFrame { ownNavigation = false }
            decisionHandler(.allow, preferences)
            return
        }
        nextDecision += 1
        let request = nextDecision
        pendingDecisions[request] = { policy in decisionHandler(policy, preferences) }
        post("view.shouldOverride", [
            "request": request,
            "url": url.absoluteString,
            "mainFrame": true,
            "redirect": false,
            "gesture": navigationAction.navigationType == .linkActivated,
            "method": navigationAction.request.httpMethod ?? "GET",
        ])
        // An extension that never answers must not stall the page.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingDecisions.removeValue(forKey: request)?(.allow)
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
            post("view.httpError", [
                "url": response.url?.absoluteString ?? "",
                "status": response.statusCode,
                "mainFrame": navigationResponse.isForMainFrame,
            ])
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        post("view.pageStarted", ["url": webView.url?.absoluteString ?? ""])
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let pageURL = webView.url
        let title = webView.title
        let host = pageURL?.host
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] all in
            MainActor.assumeIsolated {
                guard let self else { return }
                let cookies = host.map { host in all.filter { WebCookieJSON.matches(domain: $0.domain, host: host) } } ?? []
                var message: [String: Any] = [
                    "url": pageURL?.absoluteString ?? "about:blank",
                    "cookies": cookies.map(WebCookieJSON.json),
                ]
                if let title, !title.isEmpty { message["title"] = title }
                self.post("view.pageFinished", message)
            }
        }
    }

    /// Cookies a page sets from script reach the store after its load finished; send the current
    /// site's cookies again whenever the store changes so CookieManager sees them too.
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        guard let host = webView.url?.host else { return }
        cookieStore.getAllCookies { [weak self] all in
            MainActor.assumeIsolated {
                guard let self else { return }
                let cookies = all.filter { WebCookieJSON.matches(domain: $0.domain, host: host) }
                if !cookies.isEmpty { self.post("view.cookies", ["cookies": cookies.map(WebCookieJSON.json)]) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        switch kind {
        case "call":
            let args = (body["args"] as? [Any]) ?? []
            post("view.jsCall", [
                "name": body["name"] as? String ?? "",
                "method": body["method"] as? String ?? "",
                "args": args.map(Self.plain),
            ])
        case "console":
            post("view.console", [
                "message": body["message"] as? String ?? "",
                "level": body["level"] as? String ?? "log",
                "source": webView.url?.absoluteString ?? "",
                "line": 0,
            ])
        default:
            break
        }
    }

    // MARK: Helpers

    private func failed(_ error: any Error) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return } // frame load interrupted
        let failing = (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? webView.url?.absoluteString ?? ""
        post("view.error", ["url": failing, "code": Self.androidCode(error), "description": error.localizedDescription, "mainFrame": true])
    }

    private func progressChanged(_ value: Int) {
        guard value != lastProgress else { return }
        lastProgress = value
        post("view.progress", ["progress": value])
    }

    private func withCookies(_ message: [String: Any], then work: @escaping @MainActor () -> Void) {
        let cookies = WebCookieJSON.cookies(from: message["cookies"])
        if cookies.isEmpty {
            work()
        } else {
            webView.configuration.websiteDataStore.httpCookieStore.set(cookies, completion: work)
        }
    }

    private func post(_ type: String, _ fields: [String: Any]) {
        var message = fields
        message["type"] = type
        message["target"] = target
        WebBridge.post(message)
    }

    private func installScripts() {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: Self.consoleScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        for (name, methods) in interfaces {
            controller.addUserScript(WKUserScript(source: Self.interfaceScript(name: name, methods: methods),
                                                  injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
    }

    private static let consoleScript = """
    (function () {
      if (window.__shukanConsole) return; window.__shukanConsole = true;
      var post = function (level, args) {
        try {
          var text = Array.prototype.map.call(args, function (a) {
            if (typeof a === 'string') return a;
            try { return JSON.stringify(a); } catch (e) { return String(a); }
          }).join(' ');
          window.webkit.messageHandlers.\(handlerName).postMessage({ kind: 'console', level: level, message: text });
        } catch (e) {}
      };
      ['log', 'info', 'warn', 'error', 'debug'].forEach(function (level) {
        var original = console[level];
        console[level] = function () { post(level, arguments); if (original) original.apply(console, arguments); };
      });
    })();
    """

    /// Defines `window[name]` with one function per method; each posts its arguments to the host.
    private static func interfaceScript(name: String, methods: [String]) -> String {
        let quotedName = jsString(name)
        let functions = methods.map { method in
            "\(jsString(method)): function () { send(\(quotedName), \(jsString(method)), arguments); }"
        }.joined(separator: ",\n")
        return """
        (function () {
          var send = function (name, method, args) {
            var list = Array.prototype.map.call(args, function (a) {
              if (a === undefined) return null;
              if (a !== null && typeof a === 'object') { try { return JSON.stringify(a); } catch (e) { return String(a); } }
              if (typeof a === 'function') return null;
              return a;
            });
            window.webkit.messageHandlers.\(handlerName).postMessage({ kind: 'call', name: name, method: method, args: list });
          };
          window[\(quotedName)] = {
        \(functions)
          };
        })();
        """
    }

    private static func jsString(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    /// A value from WebKit as JSON text, as Android's evaluateJavascript reports it.
    nonisolated static func encode(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "null" }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        if let array = try? JSONSerialization.data(withJSONObject: [plain(value)]),
           let text = String(data: array, encoding: .utf8) {
            return String(text.dropFirst().dropLast())
        }
        return "null"
    }

    /// A value from WebKit as something JSONSerialization can write (it crashes on anything else),
    /// changed the way `JSON.stringify` changes it.
    nonisolated private static func plain(_ value: Any) -> Any {
        switch value {
        case let number as NSNumber: number.doubleValue.isFinite ? number : NSNull()
        case is NSNull, is String: value
        case let list as [Any]: list.map(plain)
        case let object as [String: Any]: object.mapValues(plain)
        case let date as Date: date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        default: String(describing: value)
        }
    }

    private static func androidCode(_ error: NSError) -> Int {
        guard error.domain == NSURLErrorDomain else { return -1 }
        switch error.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return -2
        case NSURLErrorUserAuthenticationRequired: return -4
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet: return -6
        case NSURLErrorTimedOut: return -8
        case NSURLErrorHTTPTooManyRedirects: return -9
        case NSURLErrorUnsupportedURL: return -10
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorServerCertificateHasUnknownRoot: return -11
        case NSURLErrorBadURL: return -12
        case NSURLErrorFileDoesNotExist: return -14
        default: return -1
        }
    }

    /// A rule list that blocks every network load (`setBlockNetworkLoads(true)`), compiled once.
    private static var compiledRules: WKContentRuleList?

    private static func blockingRules(_ completion: @escaping @MainActor (WKContentRuleList?) -> Void) {
        if let compiledRules { completion(compiledRules); return }
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "shukan-block-network", encodedContentRuleList: rules) { list, _ in
            MainActor.assumeIsolated {
                compiledRules = list
                completion(list)
            }
        }
    }
}

/// WKUserContentController keeps its handlers strongly; this breaks the cycle with the view.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var owner: (any WKScriptMessageHandler)?

    init(_ owner: any WKScriptMessageHandler) {
        self.owner = owner
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.userContentController(userContentController, didReceive: message)
    }
}
