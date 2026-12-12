// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.WebView on a WebKit view in the app (shukan.host.web.WebViewPeer; the app's
// side is app/Shukan/Web/). The view is never shown: it runs in the background, as extensions use it.
//
// Supported: settings (User-Agent, JavaScript, blockNetworkLoads), loadUrl (with headers),
// loadData/loadDataWithBaseURL, evaluateJavascript (the result JSON-encoded, as on Android),
// addJavascriptInterface (methods annotated @JavascriptInterface; calls are one way, the page gets
// undefined back), stopLoading, reload, goBack/goForward, the WebViewClient page, error and
// shouldOverrideUrlLoading callbacks and the WebChromeClient progress, title and console callbacks.
// Callbacks run on the host's main thread (shukan.host.MainThread) as on Android; interface calls on a
// "JavaBridge" thread. Cookies are the host's jar (CookieManager), copied to WebKit before each load and
// back after each finished load. Not supported: shouldInterceptRequest (WebKit cannot answer a page's
// requests from Java), file access, pictures of the page.
package android.webkit;

import android.content.Context;
import android.net.Uri;
import android.view.ViewGroup;
import java.util.Collections;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicLong;
import kotlinx.serialization.json.JsonArray;
import shukan.host.MainThread;
import shukan.host.web.JsInterfaces;
import shukan.host.web.WebViewPeer;

public class WebView extends ViewGroup {
    private static final AtomicLong CALLBACKS = new AtomicLong();
    private static final ExecutorService JAVA_BRIDGE = Executors.newSingleThreadExecutor(runnable -> {
        Thread thread = new Thread(runnable, "JavaBridge");
        thread.setDaemon(true);
        return thread;
    });

    private final WebSettings settings = new WebSettings(this);
    private final Map<Long, ValueCallback<String>> evalCallbacks = new ConcurrentHashMap<>();
    private final Map<String, Object> interfaces = new ConcurrentHashMap<>();
    private final WebViewPeer peer;
    private volatile WebViewClient webViewClient = new WebViewClient();
    private volatile WebChromeClient webChromeClient = new WebChromeClient();
    private volatile String url;
    private volatile String originalUrl;
    private volatile String title;
    private volatile int progress;
    private volatile boolean destroyed;

    public WebView(Context context) {
        super(context);
        peer = new WebViewPeer(new Events());
        settingsChanged();
    }

    public static void setWebContentsDebuggingEnabled(boolean enabled) {
    }

    public static ClassLoader getWebViewClassLoader() {
        return WebView.class.getClassLoader();
    }

    public WebSettings getSettings() {
        return settings;
    }

    void settingsChanged() {
        if (peer != null && !destroyed) {
            peer.settings(settings.explicitUserAgent(), settings.getJavaScriptEnabled(), settings.getBlockNetworkLoads());
        }
    }

    public void setWebViewClient(WebViewClient client) {
        webViewClient = client != null ? client : new WebViewClient();
    }

    public WebViewClient getWebViewClient() {
        return webViewClient;
    }

    public void setWebChromeClient(WebChromeClient client) {
        webChromeClient = client != null ? client : new WebChromeClient();
    }

    public WebChromeClient getWebChromeClient() {
        return webChromeClient;
    }

    public String getUrl() {
        return url;
    }

    public String getOriginalUrl() {
        return originalUrl;
    }

    public String getTitle() {
        return title;
    }

    public int getProgress() {
        return progress;
    }

    public void loadUrl(String url) {
        loadUrl(url, Collections.emptyMap());
    }

    public void loadUrl(String url, Map<String, String> additionalHttpHeaders) {
        if (destroyed || url == null) {
            return;
        }
        if (url.startsWith("javascript:")) {
            evaluateJavascript(Uri.decode(url.substring("javascript:".length())), null);
            return;
        }
        this.url = url;
        this.originalUrl = url;
        if (!peer.load(url, additionalHttpHeaders)) {
            failUnavailable(url);
        }
    }

    public void loadData(String data, String mimeType, String encoding) {
        loadDataWithBaseURL(null, data, mimeType, encoding, null);
    }

    public void loadDataWithBaseURL(String baseUrl, String data, String mimeType, String encoding, String historyUrl) {
        if (destroyed) {
            return;
        }
        String shown = baseUrl != null ? baseUrl : "about:blank";
        this.url = shown;
        this.originalUrl = shown;
        if (!peer.loadData(baseUrl, data != null ? data : "", mimeType != null ? mimeType : "text/html",
                encoding != null ? encoding : "UTF-8")) {
            failUnavailable(shown);
        }
    }

    public void evaluateJavascript(String script, ValueCallback<String> resultCallback) {
        if (destroyed) {
            return;
        }
        long id = CALLBACKS.incrementAndGet();
        if (resultCallback != null) {
            evalCallbacks.put(id, resultCallback);
        }
        if (!peer.evaluate(id, script != null ? script : "")) {
            ValueCallback<String> callback = evalCallbacks.remove(id);
            if (callback != null) {
                MainThread.EXECUTOR.execute(() -> callback.onReceiveValue(null));
            }
        }
    }

    public void addJavascriptInterface(Object object, String name) {
        if (destroyed || object == null || name == null) {
            return;
        }
        interfaces.put(name, object);
        peer.addInterface(name, JsInterfaces.methodNames(object));
    }

    public void removeJavascriptInterface(String name) {
        if (name == null) {
            return;
        }
        interfaces.remove(name);
        if (!destroyed) {
            peer.removeInterface(name);
        }
    }

    public void stopLoading() {
        if (!destroyed) {
            peer.command("view.stop");
        }
    }

    public void reload() {
        if (!destroyed) {
            peer.command("view.reload");
        }
    }

    public boolean canGoBack() {
        return false;
    }

    public void goBack() {
        if (!destroyed) {
            peer.command("view.goBack");
        }
    }

    public boolean canGoForward() {
        return false;
    }

    public void goForward() {
        if (!destroyed) {
            peer.command("view.goForward");
        }
    }

    public void clearCache(boolean includeDiskFiles) {
    }

    public void clearHistory() {
    }

    public void clearFormData() {
    }

    public void onPause() {
    }

    public void onResume() {
    }

    public void pauseTimers() {
    }

    public void resumeTimers() {
    }

    public void destroy() {
        if (destroyed) {
            return;
        }
        destroyed = true;
        interfaces.clear();
        peer.destroy();
        for (Long id : evalCallbacks.keySet()) {
            ValueCallback<String> callback = evalCallbacks.remove(id);
            if (callback != null) {
                MainThread.EXECUTOR.execute(() -> callback.onReceiveValue(null));
            }
        }
    }

    /** Without web views in the app, a load fails at once instead of never finishing. */
    private void failUnavailable(String failing) {
        MainThread.EXECUTOR.execute(() -> {
            if (destroyed) {
                return;
            }
            webViewClient.onReceivedError(this, request(failing, true, false, false, "GET"),
                    error(WebViewClient.ERROR_UNKNOWN, "Web views are not available in this host"));
            webViewClient.onPageFinished(this, failing);
        });
    }

    private void onMain(Runnable work) {
        MainThread.EXECUTOR.execute(() -> {
            if (!destroyed) {
                work.run();
            }
        });
    }

    private static WebResourceRequest request(String url, boolean mainFrame, boolean redirect, boolean gesture, String method) {
        Uri uri = Uri.parse(url);
        return new WebResourceRequest() {
            @Override
            public Uri getUrl() {
                return uri;
            }

            @Override
            public boolean isForMainFrame() {
                return mainFrame;
            }

            @Override
            public boolean isRedirect() {
                return redirect;
            }

            @Override
            public boolean hasGesture() {
                return gesture;
            }

            @Override
            public String getMethod() {
                return method;
            }

            @Override
            public Map<String, String> getRequestHeaders() {
                return Collections.emptyMap();
            }
        };
    }

    private static WebResourceError error(int code, CharSequence description) {
        return new WebResourceError() {
            @Override
            public int getErrorCode() {
                return code;
            }

            @Override
            public CharSequence getDescription() {
                return description;
            }
        };
    }

    /** What the app reports, moved onto the right threads. */
    private final class Events implements WebViewPeer.Events {
        @Override
        public void onPageStarted(String pageUrl) {
            onMain(() -> {
                url = pageUrl;
                progress = 10;
                webViewClient.onPageStarted(WebView.this, pageUrl, null);
            });
        }

        @Override
        public void onPageFinished(String pageUrl, String pageTitle) {
            onMain(() -> {
                url = pageUrl;
                progress = 100;
                webChromeClient.onProgressChanged(WebView.this, 100);
                if (pageTitle != null && !pageTitle.equals(title)) {
                    title = pageTitle;
                    webChromeClient.onReceivedTitle(WebView.this, pageTitle);
                }
                webViewClient.onPageFinished(WebView.this, pageUrl);
            });
        }

        @Override
        public void onProgress(int value) {
            onMain(() -> {
                progress = value;
                webChromeClient.onProgressChanged(WebView.this, value);
            });
        }

        @Override
        public void onError(String failing, int code, String description, boolean mainFrame) {
            onMain(() -> webViewClient.onReceivedError(WebView.this, request(failing, mainFrame, false, false, "GET"),
                    error(code, description)));
        }

        @Override
        public void onHttpError(String failing, int status, boolean mainFrame) {
            onMain(() -> webViewClient.onReceivedHttpError(WebView.this, request(failing, mainFrame, false, false, "GET"),
                    new WebResourceResponse(null, null, status, "", Collections.emptyMap(), null)));
        }

        @Override
        public void onEvalResult(long callback, String value) {
            ValueCallback<String> target = evalCallbacks.remove(callback);
            if (target != null) {
                MainThread.EXECUTOR.execute(() -> target.onReceiveValue(value));
            }
        }

        @Override
        public void onJsCall(String name, String method, JsonArray args) {
            Object target = interfaces.get(name);
            if (target == null || destroyed) {
                return;
            }
            JAVA_BRIDGE.execute(() -> {
                if (!destroyed && !JsInterfaces.invoke(target, method, args)) {
                    System.err.println("[web] JavaScript called " + name + "." + method + " with " + args.size()
                            + " arguments; no such interface method");
                }
            });
        }

        @Override
        public void onConsole(String message, String level, String source, int line) {
            ConsoleMessage.MessageLevel messageLevel;
            switch (level) {
                case "error":
                    messageLevel = ConsoleMessage.MessageLevel.ERROR;
                    break;
                case "warn":
                    messageLevel = ConsoleMessage.MessageLevel.WARNING;
                    break;
                case "debug":
                    messageLevel = ConsoleMessage.MessageLevel.DEBUG;
                    break;
                case "info":
                    messageLevel = ConsoleMessage.MessageLevel.TIP;
                    break;
                default:
                    messageLevel = ConsoleMessage.MessageLevel.LOG;
            }
            ConsoleMessage consoleMessage = new ConsoleMessage(message, source, line, messageLevel);
            onMain(() -> webChromeClient.onConsoleMessage(consoleMessage));
        }

        @Override
        public void onShouldOverride(long requestId, String target, boolean mainFrame, boolean redirect, boolean gesture,
                                     String method) {
            MainThread.EXECUTOR.execute(() -> {
                boolean override = false;
                if (!destroyed) {
                    try {
                        override = webViewClient.shouldOverrideUrlLoading(WebView.this,
                                request(target, mainFrame, redirect, gesture, method));
                    } catch (RuntimeException e) {
                        System.err.println("[web] shouldOverrideUrlLoading threw " + e);
                    }
                }
                peer.decide(requestId, !override);
            });
        }
    }
}
