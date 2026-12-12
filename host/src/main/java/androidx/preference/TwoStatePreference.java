// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.TwoStatePreference (on/off).
// The checked state is stored under the preference's key in its attached SharedPreferences
// (see Preference.persistedPreferences); setChecked only updates and persists, it does not
// ask the change listener (the caller calls callChangeListener first for a user change).
// With nothing stored, the default value applies (false unless setDefaultValue said
// otherwise); attaching to a store with no such key persists that default.
package androidx.preference;

import android.content.Context;
import android.content.SharedPreferences;

public class TwoStatePreference extends Preference {
    private CharSequence summaryOn;
    private CharSequence summaryOff;
    private boolean disableDependentsState;
    private Boolean checked;

    public TwoStatePreference(Context context) {
        super(context);
        setDefaultValue(false);
    }

    public boolean isChecked() {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null && preferences.contains(key)) {
            return preferences.getBoolean(key, defaultChecked());
        }
        return checked != null ? checked : defaultChecked();
    }

    public void setChecked(boolean checked) {
        this.checked = checked;
        persistChecked(checked);
    }

    @Override
    protected void onAttachedToSharedPreferences(SharedPreferences preferences) {
        if (preferences == null) {
            return;
        }
        String key = getKey();
        if (canPersist() && key != null && preferences.contains(key)) {
            checked = preferences.getBoolean(key, defaultChecked());
        } else if (getDefaultValue() instanceof Boolean) {
            checked = defaultChecked();
            persistChecked(checked);
        }
    }

    public CharSequence getSummaryOn() {
        return summaryOn;
    }

    public void setSummaryOn(CharSequence summaryOn) {
        this.summaryOn = summaryOn;
    }

    public CharSequence getSummaryOff() {
        return summaryOff;
    }

    public void setSummaryOff(CharSequence summaryOff) {
        this.summaryOff = summaryOff;
    }

    @Override
    public CharSequence getSummary() {
        CharSequence summary = super.getSummary();
        if (summary != null) {
            return summary;
        }
        if (isChecked() && summaryOn != null) {
            return summaryOn;
        }
        if (!isChecked() && summaryOff != null) {
            return summaryOff;
        }
        return null;
    }

    public boolean getDisableDependentsState() {
        return disableDependentsState;
    }

    public void setDisableDependentsState(boolean disableDependentsState) {
        this.disableDependentsState = disableDependentsState;
    }

    private boolean defaultChecked() {
        return getDefaultValue() instanceof Boolean value && value;
    }

    private void persistChecked(boolean value) {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null) {
            preferences.edit().putBoolean(key, value).apply();
        }
    }
}
