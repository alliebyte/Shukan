// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.WebChromeClient: progress, title and console messages.
package android.webkit;

public class WebChromeClient {
    public WebChromeClient() {
    }

    public void onProgressChanged(WebView view, int newProgress) {
    }

    public void onReceivedTitle(WebView view, String title) {
    }

    @Deprecated
    public void onConsoleMessage(String message, int lineNumber, String sourceID) {
    }

    public boolean onConsoleMessage(ConsoleMessage consoleMessage) {
        onConsoleMessage(consoleMessage.message(), consoleMessage.lineNumber(), consoleMessage.sourceId());
        return false;
    }
}
