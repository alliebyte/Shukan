// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.WebSettings for the WebView stand-in. The User-Agent, JavaScript and
// blockNetworkLoads are applied to the WebKit view; the other settings are kept and read back (WebKit has
// no equivalent, or behaves that way already).
package android.webkit;

import android.content.Context;

public class WebSettings {
    public static final int LOAD_DEFAULT = -1;
    public static final int LOAD_NORMAL = 0;
    public static final int LOAD_CACHE_ELSE_NETWORK = 1;
    public static final int LOAD_NO_CACHE = 2;
    public static final int LOAD_CACHE_ONLY = 3;
    public static final int MIXED_CONTENT_ALWAYS_ALLOW = 0;
    public static final int MIXED_CONTENT_NEVER_ALLOW = 1;
    public static final int MIXED_CONTENT_COMPATIBILITY_MODE = 2;

    private final WebView owner;
    private boolean javaScriptEnabled;
    private boolean domStorageEnabled;
    private boolean databaseEnabled;
    private boolean useWideViewPort;
    private boolean loadWithOverviewMode;
    private boolean blockNetworkImage;
    private boolean blockNetworkLoads;
    private boolean loadsImagesAutomatically = true;
    private boolean allowFileAccess;
    private boolean allowContentAccess = true;
    private boolean supportZoom = true;
    private boolean builtInZoomControls;
    private boolean displayZoomControls = true;
    private boolean javaScriptCanOpenWindowsAutomatically;
    private boolean mediaPlaybackRequiresUserGesture = true;
    private boolean supportMultipleWindows;
    private String userAgentString;
    private int cacheMode = LOAD_DEFAULT;
    private int mixedContentMode = MIXED_CONTENT_NEVER_ALLOW;
    private int textZoom = 100;

    WebSettings(WebView owner) {
        this.owner = owner;
    }

    /** The User-Agent the host's HTTP client sends by default (Android's WebView default is similar). */
    public static String getDefaultUserAgent(Context context) {
        return shukan.host.web.WebDefaults.userAgent();
    }

    public synchronized String getUserAgentString() {
        return userAgentString != null ? userAgentString : getDefaultUserAgent(null);
    }

    public synchronized void setUserAgentString(String ua) {
        userAgentString = (ua == null || ua.isEmpty()) ? null : ua;
        owner.settingsChanged();
    }

    /** The User-Agent the extension set explicitly, or null for WebKit's own. */
    synchronized String explicitUserAgent() {
        return userAgentString;
    }

    public synchronized boolean getJavaScriptEnabled() {
        return javaScriptEnabled;
    }

    public synchronized void setJavaScriptEnabled(boolean flag) {
        javaScriptEnabled = flag;
        owner.settingsChanged();
    }

    public synchronized boolean getBlockNetworkLoads() {
        return blockNetworkLoads;
    }

    public synchronized void setBlockNetworkLoads(boolean flag) {
        blockNetworkLoads = flag;
        owner.settingsChanged();
    }

    public synchronized boolean getDomStorageEnabled() { return domStorageEnabled; }
    public synchronized void setDomStorageEnabled(boolean flag) { domStorageEnabled = flag; }
    public synchronized boolean getDatabaseEnabled() { return databaseEnabled; }
    public synchronized void setDatabaseEnabled(boolean flag) { databaseEnabled = flag; }
    public synchronized boolean getUseWideViewPort() { return useWideViewPort; }
    public synchronized void setUseWideViewPort(boolean use) { useWideViewPort = use; }
    public synchronized boolean getLoadWithOverviewMode() { return loadWithOverviewMode; }
    public synchronized void setLoadWithOverviewMode(boolean overview) { loadWithOverviewMode = overview; }
    public synchronized boolean getBlockNetworkImage() { return blockNetworkImage; }
    public synchronized void setBlockNetworkImage(boolean flag) { blockNetworkImage = flag; }
    public synchronized boolean getLoadsImagesAutomatically() { return loadsImagesAutomatically; }
    public synchronized void setLoadsImagesAutomatically(boolean flag) { loadsImagesAutomatically = flag; }
    public synchronized boolean getAllowFileAccess() { return allowFileAccess; }
    public synchronized void setAllowFileAccess(boolean allow) { allowFileAccess = allow; }
    public synchronized boolean getAllowContentAccess() { return allowContentAccess; }
    public synchronized void setAllowContentAccess(boolean allow) { allowContentAccess = allow; }
    public synchronized boolean supportZoom() { return supportZoom; }
    public synchronized void setSupportZoom(boolean support) { supportZoom = support; }
    public synchronized boolean getBuiltInZoomControls() { return builtInZoomControls; }
    public synchronized void setBuiltInZoomControls(boolean enabled) { builtInZoomControls = enabled; }
    public synchronized boolean getDisplayZoomControls() { return displayZoomControls; }
    public synchronized void setDisplayZoomControls(boolean enabled) { displayZoomControls = enabled; }
    public synchronized boolean getJavaScriptCanOpenWindowsAutomatically() { return javaScriptCanOpenWindowsAutomatically; }
    public synchronized void setJavaScriptCanOpenWindowsAutomatically(boolean flag) { javaScriptCanOpenWindowsAutomatically = flag; }
    public synchronized boolean getMediaPlaybackRequiresUserGesture() { return mediaPlaybackRequiresUserGesture; }
    public synchronized void setMediaPlaybackRequiresUserGesture(boolean require) { mediaPlaybackRequiresUserGesture = require; }
    public synchronized boolean supportMultipleWindows() { return supportMultipleWindows; }
    public synchronized void setSupportMultipleWindows(boolean support) { supportMultipleWindows = support; }
    public synchronized int getCacheMode() { return cacheMode; }
    public synchronized void setCacheMode(int mode) { cacheMode = mode; }
    public synchronized int getMixedContentMode() { return mixedContentMode; }
    public synchronized void setMixedContentMode(int mode) { mixedContentMode = mode; }
    public synchronized int getTextZoom() { return textZoom; }
    public synchronized void setTextZoom(int zoom) { textZoom = zoom; }
}
