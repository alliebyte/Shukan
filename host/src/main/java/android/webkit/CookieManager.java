// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.CookieManager over the host's own cookie jar (the one every extension
// request uses), so a cookie an extension sets here is sent with its requests, and the reverse. The
// WebView stand-in and the app's web views share the same jar.
package android.webkit;

import shukan.host.HostCookies;

public class CookieManager {
    private static final CookieManager INSTANCE = new CookieManager();
    private boolean accept = true;

    private CookieManager() {
    }

    public static CookieManager getInstance() {
        return INSTANCE;
    }

    public synchronized void setAcceptCookie(boolean accept) {
        this.accept = accept;
    }

    public synchronized boolean acceptCookie() {
        return accept;
    }

    /** Android takes "example.org/path" for "http://example.org/path" here. */
    private static String address(String url) {
        return url == null || url.contains("://") ? url : "http://" + url;
    }

    /** The `Cookie` header value for the address, or null if there are none. */
    public String getCookie(String url) {
        return HostCookies.INSTANCE.get(address(url));
    }

    public void setCookie(String url, String value) {
        HostCookies.INSTANCE.set(address(url), value);
    }

    public void setCookie(String url, String value, ValueCallback<Boolean> callback) {
        boolean stored = HostCookies.INSTANCE.set(address(url), value);
        if (callback != null) {
            callback.onReceiveValue(stored);
        }
    }

    public boolean hasCookies() {
        return HostCookies.INSTANCE.hasAny();
    }

    public void removeAllCookies(ValueCallback<Boolean> callback) {
        boolean had = HostCookies.INSTANCE.hasAny();
        HostCookies.INSTANCE.clear();
        if (callback != null) {
            callback.onReceiveValue(had);
        }
    }

    public void removeAllCookie() {
        HostCookies.INSTANCE.clear();
    }

    public void removeSessionCookies(ValueCallback<Boolean> callback) {
        boolean had = HostCookies.INSTANCE.removeSessionCookies();
        if (callback != null) {
            callback.onReceiveValue(had);
        }
    }

    public void removeSessionCookie() {
        HostCookies.INSTANCE.removeSessionCookies();
    }

    public void setAcceptThirdPartyCookies(WebView webview, boolean accept) {
    }

    public boolean acceptThirdPartyCookies(WebView webview) {
        return true;
    }

    public void flush() {
    }
}
