// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.RenderProcessGoneDetail (never delivered: WebKit's content process is restarted
// by WebKit itself).
package android.webkit;

public abstract class RenderProcessGoneDetail {
    public abstract boolean didCrash();

    public abstract int rendererPriorityAtExit();
}
