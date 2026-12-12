// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal stand-in for android.app.Activity. Extensions declare an activity that
// opens a URL in the app; it only has to exist so their classes load.
package android.app;

import android.content.ContextWrapper;
import android.content.Intent;
import android.os.Bundle;

public class Activity extends ContextWrapper {
    private Intent intent = new Intent();

    public Activity() {
        super();
    }

    protected void onCreate(Bundle savedInstanceState) {
    }

    public Intent getIntent() {
        return intent;
    }

    public void setIntent(Intent intent) {
        this.intent = intent;
    }

    public void finish() {
    }
}
