// SPDX-License-Identifier: MPL-2.0
// Shūkan: data-only stand-ins for androidx.preference. Extensions describe their settings
// screens with these (a key, a title, a list of choices); the app reads that description
// and draws the screen itself in SwiftUI, so nothing here draws anything.
package androidx.preference;

import android.content.Context;
import android.content.SharedPreferences;

public class Preference {
    public interface OnPreferenceChangeListener {
        boolean onPreferenceChange(Preference preference, Object newValue);
    }

    public interface OnPreferenceClickListener {
        boolean onPreferenceClick(Preference preference);
    }

    public interface SummaryProvider<T extends Preference> {
        CharSequence provideSummary(T preference);
    }

    private final Context context;
    private String key;
    private CharSequence title;
    private CharSequence summary;
    private Object defaultValue;
    private boolean enabled = true;
    private boolean visible = true;
    private boolean persistent = true;
    private OnPreferenceChangeListener changeListener;
    private OnPreferenceClickListener clickListener;
    @SuppressWarnings("rawtypes")
    private SummaryProvider summaryProvider;
    // The preferences explicitly attached by the host (see setSharedPreferences); when null
    // the preference is unattached and its value lives only in this object.
    private SharedPreferences attachedSharedPreferences;

    public Preference(Context context) {
        this.context = context;
    }

    public Context getContext() {
        return context;
    }

    public String getKey() {
        return key;
    }

    public void setKey(String key) {
        this.key = key;
    }

    public CharSequence getTitle() {
        return title;
    }

    public void setTitle(CharSequence title) {
        this.title = title;
    }

    public CharSequence getSummary() {
        if (summaryProvider != null) {
            return summaryProvider.provideSummary(this);
        }
        return summary;
    }

    public void setSummary(CharSequence summary) {
        if (summaryProvider != null) {
            throw new IllegalStateException("Preference already has a SummaryProvider");
        }
        this.summary = summary;
    }

    @SuppressWarnings("rawtypes")
    public SummaryProvider getSummaryProvider() {
        return summaryProvider;
    }

    @SuppressWarnings("rawtypes")
    public void setSummaryProvider(SummaryProvider summaryProvider) {
        this.summaryProvider = summaryProvider;
    }

    public Object getDefaultValue() {
        return defaultValue;
    }

    public void setDefaultValue(Object defaultValue) {
        this.defaultValue = defaultValue;
    }

    public boolean isEnabled() {
        return enabled;
    }

    public void setEnabled(boolean enabled) {
        this.enabled = enabled;
    }

    public boolean isVisible() {
        return visible;
    }

    public void setVisible(boolean visible) {
        this.visible = visible;
    }

    public boolean isPersistent() {
        return persistent;
    }

    public void setPersistent(boolean persistent) {
        this.persistent = persistent;
    }

    public void setIconSpaceReserved(boolean reserved) {
    }

    public OnPreferenceChangeListener getOnPreferenceChangeListener() {
        return changeListener;
    }

    public void setOnPreferenceChangeListener(OnPreferenceChangeListener listener) {
        this.changeListener = listener;
    }

    public OnPreferenceClickListener getOnPreferenceClickListener() {
        return clickListener;
    }

    public void setOnPreferenceClickListener(OnPreferenceClickListener listener) {
        this.clickListener = listener;
    }

    public SharedPreferences getSharedPreferences() {
        return attachedSharedPreferences;
    }

    /**
     * Host-side attachment (not an AndroidX method): gives this preference, and for a group
     * its children recursively, the SharedPreferences its value is stored in. These
     * stand-ins have no PreferenceManager to do this, so the host's settings bridge calls
     * this; extension code never does. Attaching runs onAttachedToSharedPreferences, which
     * loads a stored value or persists the default (see there).
     */
    public void setSharedPreferences(SharedPreferences sharedPreferences) {
        this.attachedSharedPreferences = sharedPreferences;
        onAttachedToSharedPreferences(sharedPreferences);
    }

    /**
     * Called when the host attaches SharedPreferences to this preference. The base class
     * does nothing; value subclasses load the stored value under their key, or, when the
     * store has no such key and a default is set, take and persist the default.
     */
    protected void onAttachedToSharedPreferences(SharedPreferences preferences) {
    }

    /** Asks the change listener about a new value; false means the change is vetoed. */
    public boolean callChangeListener(Object newValue) {
        return changeListener == null || changeListener.onPreferenceChange(this, newValue);
    }

    /** Whether this preference may read and write its value in SharedPreferences. */
    protected boolean canPersist() {
        return attachedSharedPreferences != null && persistent && key != null && !key.isEmpty();
    }

    /**
     * The SharedPreferences this preference's value is stored in, or null when reading and
     * writing must stay in memory: when nothing is attached, persistence is off, or the key
     * is null or empty. In particular an unattached preference never falls back to the
     * context's default preferences file.
     */
    protected SharedPreferences persistedPreferences() {
        return canPersist() ? attachedSharedPreferences : null;
    }
}
