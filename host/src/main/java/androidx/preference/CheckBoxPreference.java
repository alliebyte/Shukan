// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.CheckBoxPreference (an on/off checkbox).
package androidx.preference;

import android.content.Context;

public class CheckBoxPreference extends TwoStatePreference {
    public CheckBoxPreference(Context context) {
        super(context);
    }
}
