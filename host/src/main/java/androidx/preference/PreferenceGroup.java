// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.PreferenceGroup.
package androidx.preference;

import android.content.Context;
import android.content.SharedPreferences;
import java.util.ArrayList;
import java.util.List;

public abstract class PreferenceGroup extends Preference {
    private final List<Preference> children = new ArrayList<>();

    public PreferenceGroup(Context context) {
        super(context);
    }

    @Override
    protected void onAttachedToSharedPreferences(SharedPreferences preferences) {
        for (Preference child : children) {
            child.setSharedPreferences(preferences);
        }
    }

    public boolean addPreference(Preference preference) {
        boolean added = children.add(preference);
        SharedPreferences preferences = getSharedPreferences();
        if (added && preferences != null) {
            preference.setSharedPreferences(preferences);
        }
        return added;
    }

    public boolean removePreference(Preference preference) {
        return children.remove(preference);
    }

    public void removeAll() {
        children.clear();
    }

    public int getPreferenceCount() {
        return children.size();
    }

    public Preference getPreference(int index) {
        return children.get(index);
    }

    public Preference findPreference(CharSequence key) {
        if (key == null) {
            return null;
        }
        String target = key.toString();
        for (Preference preference : children) {
            if (target.equals(preference.getKey())) {
                return preference;
            }
            if (preference instanceof PreferenceGroup group) {
                Preference found = group.findPreference(key);
                if (found != null) {
                    return found;
                }
            }
        }
        return null;
    }
}
