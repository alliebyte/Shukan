// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.MultiSelectListPreference (a set of
// choices from a list). The values are stored under the preference's key in its attached
// SharedPreferences (see Preference.persistedPreferences); setValues only updates and
// persists, it does not ask the change listener (the caller calls callChangeListener first
// for a user change). With nothing stored, the default value applies; attaching to a store
// with no such key persists that default.
package androidx.preference;

import android.content.Context;
import android.content.SharedPreferences;
import java.util.HashSet;
import java.util.Set;

public class MultiSelectListPreference extends DialogPreference {
    private CharSequence[] entries;
    private CharSequence[] entryValues;
    private Set<String> values;
    private boolean valuesSet;

    public MultiSelectListPreference(Context context) {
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

    public Set<String> getValues() {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null && preferences.contains(key)) {
            Set<String> stored = preferences.getStringSet(key, null);
            return stored != null ? new HashSet<>(stored) : defaultValues();
        }
        if (valuesSet) {
            return values != null ? new HashSet<>(values) : new HashSet<>();
        }
        return defaultValues();
    }

    public void setValues(Set<String> values) {
        this.values = values != null ? new HashSet<>(values) : null;
        this.valuesSet = true;
        persistValues(this.values);
    }

    @Override
    protected void onAttachedToSharedPreferences(SharedPreferences preferences) {
        if (preferences == null) {
            return;
        }
        String key = getKey();
        if (canPersist() && key != null && preferences.contains(key)) {
            Set<String> stored = preferences.getStringSet(key, null);
            values = stored != null ? new HashSet<>(stored) : null;
            valuesSet = true;
        } else if (getDefaultValue() instanceof Set) {
            values = defaultValues();
            valuesSet = true;
            persistValues(values);
        }
    }

    private void persistValues(Set<String> value) {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null) {
            preferences.edit().putStringSet(key, value != null ? new HashSet<>(value) : null).apply();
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

    @SuppressWarnings("unchecked")
    private Set<String> defaultValues() {
        if (getDefaultValue() instanceof Set<?> set) {
            return new HashSet<>((Set<String>) set);
        }
        return new HashSet<>();
    }
}
