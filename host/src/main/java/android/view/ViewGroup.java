// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only android.view.ViewGroup (the base class of WebView). It holds no children: the host
// never lays out Android views.
package android.view;

import android.content.Context;

public class ViewGroup extends View implements ViewParent {
    public ViewGroup(Context context) {
        super(context);
    }

    public void addView(View child) {
    }

    public void removeView(View view) {
    }

    public void removeAllViews() {
    }

    public int getChildCount() {
        return 0;
    }

    public View getChildAt(int index) {
        return null;
    }
}
