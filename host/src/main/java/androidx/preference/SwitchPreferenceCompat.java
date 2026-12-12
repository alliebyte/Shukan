// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.SwitchPreferenceCompat (an on/off switch).
package androidx.preference;

import android.content.Context;

public class SwitchPreferenceCompat extends TwoStatePreference {
    public SwitchPreferenceCompat(Context context) {
        super(context);
    }
}
