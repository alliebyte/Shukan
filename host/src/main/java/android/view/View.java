// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for android.view.View. The host never shows Android dialogs
// (settings will be native SwiftUI in a later milestone), so a view here only holds plain
// fields (id, tag, enabled, visibility, context) and keeps the signatures extensions link
// against. There are no child views, so findViewById returns this view when its id matches
// and null otherwise, and getRootView returns this view. post queues the runnable on the
// host Handler, which is how this host runs posted work (its Looper has no queue of its
// own; Handler runs the work on a shared background thread) -- post is asynchronous, as
// on Android.
package android.view;

import android.content.Context;
import android.os.Handler;

public class View {
    public static final int VISIBLE = 0;
    public static final int INVISIBLE = 4;
    public static final int GONE = 8;
    public static final int NO_ID = -1;

    private final Context context;
    private int id = NO_ID;
    private Object tag;
    private boolean enabled = true;
    private int visibility = VISIBLE;

    public View() {
        this(null);
    }

    public View(Context context) {
        this.context = context;
    }

    public Context getContext() {
        return context;
    }

    public int getId() {
        return id;
    }

    public void setId(int id) {
        this.id = id;
    }

    public Object getTag() {
        return tag;
    }

    public void setTag(Object tag) {
        this.tag = tag;
    }

    public boolean isEnabled() {
        return enabled;
    }

    public void setEnabled(boolean enabled) {
        this.enabled = enabled;
    }

    public int getVisibility() {
        return visibility;
    }

    public void setVisibility(int visibility) {
        this.visibility = visibility;
    }

    public View findViewById(int id) {
        return id != NO_ID && id == this.id ? this : null;
    }

    public View getRootView() {
        return this;
    }

    /** Views here are never attached to a parent. */
    public ViewParent getParent() {
        return null;
    }

    public boolean post(Runnable action) {
        return new Handler().post(action);
    }
}
