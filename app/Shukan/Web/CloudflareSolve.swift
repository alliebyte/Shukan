//
//  CloudflareSolve.swift
//  Shukan
//
//  Passes one site's Cloudflare check for the host (`cf.solve`): the page loads in a hidden WebKit
//  view with WebKit's own (Safari) User-Agent after the site's old Cloudflare cookies are deleted,
//  so the solve is fresh. Most checks pass by themselves; if none has after the hidden phase and
//  the page really is a check, it is shown in a sheet so the reader can tap it. Done when a new
//  `cf_clearance` cookie appears; the site's cookies and the User-Agent go back to the host
//  (`cf.done`), which copies them into the extensions' cookie jar.
//

import UIKit
import WebKit

@MainActor
final class CloudflareSolve: NSObject, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    private let target: Int64
    private let url: URL
    private let host: String
    private let seed: [HTTPCookie]
    private let hidden: TimeInterval
    private let timeout: TimeInterval
    private let ended: () -> Void

    private var webView: WKWebView?
    private var sheet: UINavigationController?
    /// The sheet's title: the site of the page on screen, which may have led away from `host`. A long
    /// name loses its start, because its end says whose site it is.
    private let siteLabel = UILabel()
    private var timer: Timer?
    private var started = Date()
    private var finished = false
    private var checking = false

    init(target: Int64, url: URL, cookies: [HTTPCookie], hidden: TimeInterval, timeout: TimeInterval,
         ended: @escaping () -> Void) {
        self.target = target
        self.url = url
        self.host = url.host ?? ""
        self.seed = cookies
        self.hidden = hidden
        self.timeout = timeout
        self.ended = ended
        siteLabel.text = host
        siteLabel.font = .preferredFont(forTextStyle: .headline)
        siteLabel.lineBreakMode = .byTruncatingHead
    }

    func start() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = WebBridge.safariApplicationName
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        WebBridge.hide(webView)
        log("start")

        let store = configuration.websiteDataStore.httpCookieStore
        let host = self.host
        store.delete(where: { WebCookieJSON.isCloudflare($0.name) && WebCookieJSON.matches(domain: $0.domain, host: host) }) { [weak self] in
            guard let self, !self.finished else { return }
            store.set(self.seed) { [weak self] in
                guard let self, !self.finished, let webView = self.webView else { return }
                self.started = Date()
                webView.load(URLRequest(url: self.url))
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
            }
        }
    }

    func cancel() {
        finish(ok: false, reason: "cancelled", cookies: [], userAgent: nil)
    }

    private func tick() {
        guard !finished, !checking, let webView else { return }
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > timeout {
            finish(ok: false, reason: "timeout", cookies: [], userAgent: nil)
            return
        }
        checking = true
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] all in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                let mine = all.filter { WebCookieJSON.matches(domain: $0.domain, host: self.host) }
                if mine.contains(where: { $0.name == "cf_clearance" }) {
                    self.cleared(mine)
                } else if elapsed > self.hidden, self.sheet == nil {
                    self.checkThenAsk()
                } else {
                    self.checking = false
                }
            }
        }
    }

    /// After the hidden phase: shows the sheet if the page is a check, gives up if it is not (a ban).
    private func checkThenAsk() {
        guard let webView else { return }
        let probe = """
        (function () {
          if (window._cf_chl_opt) return true;
          if (document.querySelector('script[src*="challenge-platform"], #challenge-form, #cf-challenge-running, #turnstile-wrapper, .cf-turnstile')) return true;
          // Cloudflare's error page ("Sorry, you have been blocked") has the same title as old checks.
          if (document.querySelector('#cf-error-details, .cf-error-details, [data-translate="block_headline"]')) return false;
          return !!document.title && /just a moment|attention required|un instant|einen moment/i.test(document.title);
        })()
        """
        webView.evaluateJavaScript(probe) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                self.checking = false
                if (result as? Bool) == true || webView.isLoading {
                    self.showSheet()
                } else {
                    self.finish(ok: false, reason: "blocked", cookies: [], userAgent: nil)
                }
            }
        }
    }

    private func cleared(_ cookies: [HTTPCookie]) {
        guard let webView else { return }
        webView.evaluateJavaScript("navigator.userAgent") { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                self.finish(ok: true, reason: nil, cookies: cookies, userAgent: result as? String)
            }
        }
    }

    private func showSheet() {
        guard let webView, let presenter = WebBridge.presenter else { return }
        log("showing the sheet")
        let controller = UIViewController()
        controller.navigationItem.titleView = siteLabel
        controller.navigationItem.prompt = String(localized: "Complete the check to continue")
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.cancel() })
        webView.removeFromSuperview()
        webView.alpha = 1
        webView.isUserInteractionEnabled = true
        webView.frame = controller.view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(webView)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.presentationController?.delegate = self
        sheet = navigation
        presenter.present(navigation, animated: true)
    }

    /// Only once a page is on screen: before that `url` may already name a site still loading.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        siteLabel.text = webView.url?.host
        siteLabel.sizeToFit()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        sheet = nil
        cancel()
    }

    private func finish(ok: Bool, reason: String?, cookies: [HTTPCookie], userAgent: String?) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        let interactive = sheet != nil
        sheet?.dismiss(animated: true)
        sheet = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        var message: [String: Any] = ["type": "cf.done", "target": target, "ok": ok, "interactive": interactive]
        if let reason { message["reason"] = reason }
        if let userAgent { message["userAgent"] = userAgent }
        if ok { message["cookies"] = cookies.map(WebCookieJSON.json) }
        WebBridge.post(message)
        log(ok ? "passed" : "not passed (\(reason ?? "?"))")
        ended()
    }

    private func log(_ text: String) {
        #if DEBUG
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        try? FileHandle.standardError.write(contentsOf: Data("[web] cloudflare \(host): \(text) (\(elapsed) ms)\n".utf8))
        #endif
    }
}
