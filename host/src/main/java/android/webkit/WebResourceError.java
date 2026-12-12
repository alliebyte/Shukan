// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.WebResourceError.
package android.webkit;

public abstract class WebResourceError {
    public abstract int getErrorCode();

    public abstract CharSequence getDescription();
}
