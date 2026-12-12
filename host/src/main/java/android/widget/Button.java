// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for android.widget.Button. Settings code reaches it through
// the root view's findViewById to enable or disable a dialog's OK button; the host shows
// no dialog, so it is just a View holding fields (enabled included) and nothing more.
package android.widget;

import android.content.Context;
import android.view.View;

public class Button extends View {
    public Button() {
        super();
    }

    public Button(Context context) {
        super(context);
    }
}
