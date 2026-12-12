// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal stand-in for android.app.Application. The host creates one and
// registers it with Injekt, because extensions ask for it to reach their preferences.
package android.app;

import android.content.ContextWrapper;

public class Application extends ContextWrapper {
    public Application() {
        super();
    }

    public void onCreate() {
    }
}
