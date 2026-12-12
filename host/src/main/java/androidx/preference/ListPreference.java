// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.ListPreference (a choice from a list).
// The value is stored under the preference's key in its attached SharedPreferences (see
// Preference.persistedPreferences); setValue only updates and persists, it does not ask the
// change listener (the caller calls callChangeListener first for a user change). With
// nothing stored, the default value applies; attaching to a store with no such key persists
// that default. setValue(null) is an explicit value: getValue then returns null, not the
// default, because valueSet distinguishes it from never having been set.
package androidx.preference;

import android.content.Context;
import android.content.SharedPreferences;
import java.util.IllegalFormatException;

public class ListPreference extends DialogPreference {
    public static class SimpleSummaryProvider implements Preference.SummaryProvider<ListPreference> {
        private static SimpleSummaryProvider instance;

        private SimpleSummaryProvider() {
        }

        public static SimpleSummaryProvider getInstance() {
            if (instance == null) {
                instance = new SimpleSummaryProvider();
            }
            return instance;
        }

        @Override
        public CharSequence provideSummary(ListPreference preference) {
            CharSequence entry = preference.getEntry();
            return entry == null ? "Not set" : entry;
        }
    }

    private CharSequence[] entries;
    private CharSequence[] entryValues;
    private String value;
    private boolean valueSet;

    public ListPreference(Context context) {
        super(context);
    }

    public CharSequence[] getEntries() {
        return entries;
    }

    public void setEntries(CharSequence[] entries) {
        this.entries = entries;
    }

    public CharSequence[] getEntryValues() {
        return entryValues;
    }

    public void setEntryValues(CharSequence[] entryValues) {
        this.entryValues = entryValues;
    }

    public String getValue() {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null && preferences.contains(key)) {
            return preferences.getString(key, defaultValue());
        }
        return valueSet ? value : defaultValue();
    }

    public void setValue(String value) {
        this.value = value;
        this.valueSet = true;
        persistValue(value);
    }

    @Override
    protected void onAttachedToSharedPreferences(SharedPreferences preferences) {
        if (preferences == null) {
            return;
        }
        String key = getKey();
        if (canPersist() && key != null && preferences.contains(key)) {
            value = preferences.getString(key, defaultValue());
            valueSet = true;
        } else if (getDefaultValue() instanceof String) {
            value = defaultValue();
            valueSet = true;
            persistValue(value);
        }
    }

    private void persistValue(String value) {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null) {
            preferences.edit().putString(key, value).apply();
        }
    }

    private String defaultValue() {
        return getDefaultValue() instanceof String defaultValue ? defaultValue : null;
    }

    public void setValueIndex(int index) {
        if (entryValues != null) {
            setValue(entryValues[index].toString());
        }
    }

    public int findIndexOfValue(String value) {
        if (value != null && entryValues != null) {
            for (int i = entryValues.length - 1; i >= 0; i--) {
                if (entryValues[i].toString().equals(value)) {
                    return i;
                }
            }
        }
        return -1;
    }

    public CharSequence getEntry() {
        int index = findIndexOfValue(getValue());
        return (index >= 0 && entries != null) ? entries[index] : null;
    }

    @Override
    public CharSequence getSummary() {
        if (getSummaryProvider() != null) {
            return super.getSummary();
        }
        CharSequence summary = super.getSummary();
        if (summary == null) {
            return null;
        }
        CharSequence entry = getEntry();
        try {
            String formatted = String.format(summary.toString(), entry == null ? "" : entry);
            return formatted.equals(summary.toString()) ? summary : formatted;
        } catch (IllegalFormatException ignored) {
            return summary;
        }
    }
}
