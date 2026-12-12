// SPDX-License-Identifier: MPL-2.0
// Shūkan: app.cash.quickjs.QuickJsException, thrown when a script fails (see QuickJs).
package app.cash.quickjs;

public final class QuickJsException extends RuntimeException {
    public QuickJsException(String message) {
        super(message);
    }

    public QuickJsException(String message, String jsStackTrace) {
        super(jsStackTrace == null ? message : message + "\n" + jsStackTrace);
    }
}
