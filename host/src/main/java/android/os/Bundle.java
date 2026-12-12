// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal stand-in for android.os.Bundle (a string-keyed map of values).
package android.os;

import java.util.HashMap;
import java.util.Map;
import java.util.Set;

public class Bundle {
    private final Map<String, Object> values = new HashMap<>();

    public Bundle() {
    }

    public int size() {
        return values.size();
    }

    public boolean isEmpty() {
        return values.isEmpty();
    }

    public boolean containsKey(String key) {
        return values.containsKey(key);
    }

    public Set<String> keySet() {
        return values.keySet();
    }

    public void remove(String key) {
        values.remove(key);
    }

    public void putString(String key, String value) {
        values.put(key, value);
    }

    public String getString(String key) {
        Object value = values.get(key);
        return (value instanceof String) ? (String) value : null;
    }

    public String getString(String key, String defaultValue) {
        String value = getString(key);
        return (value != null) ? value : defaultValue;
    }

    public void putBoolean(String key, boolean value) {
        values.put(key, value);
    }

    public boolean getBoolean(String key, boolean defaultValue) {
        Object value = values.get(key);
        return (value instanceof Boolean) ? (Boolean) value : defaultValue;
    }

    public void putInt(String key, int value) {
        values.put(key, value);
    }

    public int getInt(String key, int defaultValue) {
        Object value = values.get(key);
        return (value instanceof Integer) ? (Integer) value : defaultValue;
    }

    public void putLong(String key, long value) {
        values.put(key, value);
    }

    public long getLong(String key, long defaultValue) {
        Object value = values.get(key);
        return (value instanceof Long) ? (Long) value : defaultValue;
    }
}
