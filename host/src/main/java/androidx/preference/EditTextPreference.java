// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for androidx.preference.EditTextPreference (a text value).
// The text is stored under the preference's key in its attached SharedPreferences (see
// Preference.persistedPreferences); setText only updates and persists, it does not ask the
// change listener (the caller calls callChangeListener first for a user change). With
// nothing stored, the default value applies; attaching to a store with no such key persists
// that default. setText(null) is an explicit value: getText then returns null, not the
// default, because textSet distinguishes it from never having been set.
package androidx.preference;

import android.annotation.NonNull;
import android.annotation.Nullable;
import android.content.Context;
import android.content.SharedPreferences;
import android.widget.EditText;

public class EditTextPreference extends DialogPreference {
    public interface OnBindEditTextListener {
        void onBindEditText(@NonNull EditText editText);
    }

    public static class SimpleSummaryProvider implements Preference.SummaryProvider<EditTextPreference> {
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
        public CharSequence provideSummary(EditTextPreference preference) {
            String text = preference.getText();
            return text == null || text.isEmpty() ? "Not set" : text;
        }
    }

    private String text;
    private boolean textSet;
    private OnBindEditTextListener onBindEditTextListener;

    public EditTextPreference(Context context) {
        super(context);
    }

    public String getText() {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null && preferences.contains(key)) {
            return preferences.getString(key, defaultText());
        }
        return textSet ? text : defaultText();
    }

    public void setText(String text) {
        this.text = text;
        this.textSet = true;
        persistText(text);
    }

    @Override
    protected void onAttachedToSharedPreferences(SharedPreferences preferences) {
        if (preferences == null) {
            return;
        }
        String key = getKey();
        if (canPersist() && key != null && preferences.contains(key)) {
            text = preferences.getString(key, defaultText());
            textSet = true;
        } else if (getDefaultValue() instanceof String) {
            text = defaultText();
            textSet = true;
            persistText(text);
        }
    }

    private void persistText(String value) {
        String key = getKey();
        SharedPreferences preferences = persistedPreferences();
        if (preferences != null && key != null) {
            preferences.edit().putString(key, value).apply();
        }
    }

    @Nullable
    public OnBindEditTextListener getOnBindEditTextListener() {
        return onBindEditTextListener;
    }

    public void setOnBindEditTextListener(@Nullable OnBindEditTextListener onBindEditTextListener) {
        this.onBindEditTextListener = onBindEditTextListener;
    }

    private String defaultText() {
        return getDefaultValue() instanceof String value ? value : null;
    }
}
