//
//  WebBridge.swift
//  Shukan
//
//  The app's side of the host's web view channel (Natives/ShukanWeb.c; the host's side is
//  shukan.host.web): WebKit views the host asks for, to pass a site's Cloudflare check
//  (`CloudflareSolve`) and to back `android.webkit.WebView` for extensions (`HostWebView`).
//  Messages are JSON objects; the bridge contract's "Web views" section lists them. Everything
//  here runs on the main thread; messages from the host arrive on a Java thread and are moved
//  there at once.
//

import Foundation
import UIKit
import WebKit

@MainActor
final class WebBridge {
    static let shared = WebBridge()

    private var solves: [Int64: CloudflareSolve] = [:]
    private var views: [Int64: HostWebView] = [:]

    /// Tells the host that web views exist. Call once at launch, before the VM starts.
    nonisolated static func install() {
        shukan_web_install(webBridgeReceive)
    }

    /// Sends one message to the host (any thread).
    nonisolated static func post(_ message: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) {
                shukan_web_post(base, raw.count)
            }
        }
    }

    fileprivate func receive(_ data: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let op = message["op"] as? String,
              let target = (message["target"] as? NSNumber)?.int64Value else { return }
        if op.hasPrefix("cf.") {
            handleSolve(op, target, message)
        } else if op.hasPrefix("view.") {
            handleView(op, target, message)
        }
    }

    private func handleSolve(_ op: String, _ target: Int64, _ message: [String: Any]) {
        switch op {
        case "cf.solve":
            guard let text = message["url"] as? String, let url = URL(string: text), url.host != nil else {
                Self.post(["type": "cf.done", "target": target, "ok": false, "reason": "badUrl"])
                return
            }
            let solve = CloudflareSolve(
                target: target, url: url,
                cookies: WebCookieJSON.cookies(from: message["cookies"]),
                hidden: Self.seconds(message["hiddenMs"], default: 10),
                timeout: Self.seconds(message["timeoutMs"], default: 100)
            ) { [weak self] in self?.solves[target] = nil }
            solves[target] = solve
            solve.start()
        case "cf.cancel":
            solves[target]?.cancel()
        default:
            break
        }
    }

    private func handleView(_ op: String, _ target: Int64, _ message: [String: Any]) {
        if op == "view.create" {
            views[target] = HostWebView(target: target)
            return
        }
        guard let view = views[target] else { return }
        switch op {
        case "view.settings": view.apply(settings: message)
        case "view.load": view.load(message)
        case "view.loadData": view.loadData(message)
        case "view.eval": view.evaluate(message)
        case "view.addInterface": view.addInterface(message)
        case "view.removeInterface": view.removeInterface(message)
        case "view.decide": view.decide(message)
        case "view.stop": view.stop()
        case "view.reload": view.webView.reload()
        case "view.goBack": view.webView.goBack()
        case "view.goForward": view.webView.goForward()
        case "view.destroy":
            view.destroy()
            views[target] = nil
        default:
            break
        }
    }

    private static func seconds(_ value: Any?, default fallback: TimeInterval) -> TimeInterval {
        guard let milliseconds = (value as? NSNumber)?.doubleValue, milliseconds > 0 else { return fallback }
        return milliseconds / 1000
    }

    /// The window the hidden web views live in (behind everything, so WebKit keeps running their
    /// timers and animation frames) and sheets are presented from.
    static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive } + scenes
        for scene in active {
            if let key = scene.keyWindow { return key }
            if let first = scene.windows.first { return first }
        }
        return nil
    }

    /// Puts a web view into the window, behind the app's own views and almost transparent.
    /// The end of the User-Agent every web view reports. WebKit's own stops at "Mobile/15E148";
    /// Safari adds its version and name, and sites' bot checks pass Safari's more readily.
    static var safariApplicationName: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1"
    }

    static func hide(_ webView: WKWebView) {
        guard let window else { return }
        webView.frame = window.bounds
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        window.insertSubview(webView, at: 0)
    }

    /// The front-most view controller, to present a sheet from.
    static var presenter: UIViewController? {
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

/// Called by the host on a Java thread with one message; copies it and moves to the main thread.
private let webBridgeReceive: shukan_web_handler = { bytes, length in
    guard let bytes, length > 0 else { return }
    let data = Data(bytes: bytes, count: length)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { WebBridge.shared.receive(data) }
    }
}

/// Cookies between WebKit (`HTTPCookie`) and the JSON the host uses (bridge contract, "Cookies").
nonisolated enum WebCookieJSON {
    static func json(_ cookie: HTTPCookie) -> [String: Any] {
        var json: [String: Any] = [
            "name": cookie.name,
            "value": cookie.value,
            "domain": cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain,
            "path": cookie.path.isEmpty ? "/" : cookie.path,
            "hostOnly": !cookie.domain.hasPrefix("."),
            "secure": cookie.isSecure,
            "httpOnly": cookie.isHTTPOnly,
        ]
        if let expires = cookie.expiresDate {
            json["expiresAt"] = Int64(expires.timeIntervalSince1970 * 1000)
        }
        return json
    }

    static func cookies(from value: Any?) -> [HTTPCookie] {
        (value as? [[String: Any]] ?? []).compactMap(cookie)
    }

    static func cookie(_ json: [String: Any]) -> HTTPCookie? {
        guard let name = json["name"] as? String, let value = json["value"] as? String,
              let domain = json["domain"] as? String, !domain.isEmpty else { return nil }
        let hostOnly = (json["hostOnly"] as? Bool) ?? true
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: hostOnly ? domain : "." + domain,
            .path: (json["path"] as? String) ?? "/",
        ]
        if (json["secure"] as? Bool) == true { properties[.secure] = "TRUE" }
        if (json["httpOnly"] as? Bool) == true { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let expires = (json["expiresAt"] as? NSNumber)?.doubleValue {
            properties[.expires] = Date(timeIntervalSince1970: expires / 1000)
        }
        return HTTPCookie(properties: properties)
    }

    /// Whether a cookie for `domain` (as WebKit stores it, maybe with a leading dot) is sent to `host`.
    static func matches(domain: String, host: String) -> Bool {
        let bare = (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
        let host = host.lowercased()
        return host == bare || host.hasSuffix("." + bare)
    }

    static func isCloudflare(_ name: String) -> Bool {
        name == "cf_clearance" || name.hasPrefix("__cf") || name.hasPrefix("cf_chl")
    }
}

extension WKHTTPCookieStore {
    /// Stores every cookie, then calls `completion` (on the main thread).
    func set(_ cookies: [HTTPCookie], completion: @escaping @MainActor () -> Void) {
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { completion() } }
    }

    /// Deletes the cookies `predicate` picks, then calls `completion` (on the main thread).
    func delete(where predicate: @escaping (HTTPCookie) -> Bool, completion: @escaping @MainActor () -> Void) {
        getAllCookies { all in
            let group = DispatchGroup()
            for cookie in all where predicate(cookie) {
                group.enter()
                self.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main) { MainActor.assumeIsolated { completion() } }
        }
    }
}
