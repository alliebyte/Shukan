// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for android.widget.Toast. Extensions show one for settings
// feedback (for example that a change needs a restart); the host has no screen to show it
// on, so makeText keeps the text and show logs it and does nothing else.
package android.widget;

import android.content.Context;
import android.util.Log;

public class Toast {
    public static final int LENGTH_SHORT = 0;
    public static final int LENGTH_LONG = 1;

    private final CharSequence text;
    private final int textResourceId;
    private final int duration;

    public Toast(Context context) {
        this(null, 0, LENGTH_SHORT);
    }

    private Toast(CharSequence text, int textResourceId, int duration) {
        this.text = text;
        this.textResourceId = textResourceId;
        this.duration = duration;
    }

    public static Toast makeText(Context context, CharSequence text, int duration) {
        return new Toast(text, 0, duration);
    }

    public static Toast makeText(Context context, int resId, int duration) {
        return new Toast(null, resId, duration);
    }

    public void show() {
        // The host has no resources to resolve a resource-id toast against; log its id.
        Log.i("Toast", text != null ? text.toString() : String.valueOf(textResourceId));
    }

    public int getDuration() {
        return duration;
    }
}
