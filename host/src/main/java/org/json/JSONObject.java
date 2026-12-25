// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONObject. It answers as Android's class does, also where
// that differs from other org.json versions: getString converts, optDouble falls back to NaN, put keeps
// the given object as it is, and the two-argument constructor copies the names it is given.
package org.json;

import java.util.ArrayList;
import java.util.Collection;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;

public class JSONObject {

    public static final Object NULL = new Object() {
        @Override
        public boolean equals(Object o) {
            return o == this || o == null;
        }

        @Override
        public int hashCode() {
            return 0;
        }

        @Override
        public String toString() {
            return "null";
        }
    };

    private final LinkedHashMap<String, Object> nameValuePairs;

    public JSONObject() {
        nameValuePairs = new LinkedHashMap<>();
    }

    /** Values are wrapped (see wrap), so null stays, as NULL. */
    @SuppressWarnings("rawtypes")
    public JSONObject(Map copyFrom) {
        this();
        for (Map.Entry<?, ?> entry : ((Map<?, ?>) copyFrom).entrySet()) {
            String key = (String) entry.getKey();
            if (key == null) {
                throw new NullPointerException("key == null");
            }
            nameValuePairs.put(key, wrap(entry.getValue()));
        }
    }

    /** Copies the listed names; those copyFrom does not have are left out. */
    public JSONObject(JSONObject copyFrom, String[] names) throws JSONException {
        this();
        for (String name : names) {
            Object value = copyFrom.opt(name);
            if (value != null) {
                nameValuePairs.put(name, value);
            }
        }
    }

    public JSONObject(String json) throws JSONException {
        this(new JSONTokener(json));
    }

    public JSONObject(JSONTokener readFrom) throws JSONException {
        Object object = readFrom.nextValue();
        if (!(object instanceof JSONObject)) {
            throw JSON.mismatch(object, "JSONObject");
        }
        nameValuePairs = ((JSONObject) object).nameValuePairs;
    }

    public int length() {
        return nameValuePairs.size();
    }

    private static String checkName(String name) throws JSONException {
        if (name == null) {
            throw new JSONException("Names must be non-null");
        }
        return name;
    }

    public JSONObject put(String name, boolean value) throws JSONException {
        nameValuePairs.put(checkName(name), value);
        return this;
    }

    public JSONObject put(String name, double value) throws JSONException {
        nameValuePairs.put(checkName(name), JSON.checkDouble(value));
        return this;
    }

    public JSONObject put(String name, int value) throws JSONException {
        nameValuePairs.put(checkName(name), value);
        return this;
    }

    public JSONObject put(String name, long value) throws JSONException {
        nameValuePairs.put(checkName(name), value);
        return this;
    }

    /** Null removes the name. Other values are kept as they are; only numbers are checked. */
    public JSONObject put(String name, Object value) throws JSONException {
        if (value == null) {
            nameValuePairs.remove(name);
            return this;
        }
        JSON.checkNumber(value);
        nameValuePairs.put(checkName(name), value);
        return this;
    }

    public JSONObject putOpt(String name, Object value) throws JSONException {
        return name == null || value == null ? this : put(name, value);
    }

    public JSONObject accumulate(String name, Object value) throws JSONException {
        Object current = nameValuePairs.get(checkName(name));
        if (current == null) {
            return put(name, value);
        }
        if (current instanceof JSONArray) {
            ((JSONArray) current).checkedPut(value);
        } else {
            JSONArray array = new JSONArray();
            array.checkedPut(current);
            array.checkedPut(value);
            nameValuePairs.put(name, array);
        }
        return this;
    }

    public JSONObject append(String name, Object value) throws JSONException {
        Object current = nameValuePairs.get(checkName(name));
        if (current == null) {
            current = new JSONArray();
            nameValuePairs.put(name, current);
        } else if (!(current instanceof JSONArray)) {
            throw new JSONException("Key " + name + " is not a JSONArray");
        }
        ((JSONArray) current).checkedPut(value);
        return this;
    }

    /** Returns the value the name had, or null. */
    public Object remove(String name) {
        return nameValuePairs.remove(name);
    }

    public boolean has(String name) {
        return nameValuePairs.containsKey(name);
    }

    public boolean isNull(String name) {
        Object object = opt(name);
        return object == null || object == NULL;
    }

    public Object opt(String name) {
        return nameValuePairs.get(name);
    }

    public Object get(String name) throws JSONException {
        Object object = nameValuePairs.get(name);
        if (object == null) {
            throw new JSONException("No value for " + name);
        }
        return object;
    }

    public boolean getBoolean(String name) throws JSONException {
        Object object = get(name);
        Boolean result = JSON.toBoolean(object);
        if (result == null) throw JSON.mismatch(name, object, "boolean");
        return result;
    }

    public boolean optBoolean(String name) {
        return optBoolean(name, false);
    }

    public boolean optBoolean(String name, boolean fallback) {
        Boolean result = JSON.toBoolean(opt(name));
        return result != null ? result : fallback;
    }

    public double getDouble(String name) throws JSONException {
        Object object = get(name);
        Number result = JSON.toNumber(object);
        if (result == null) throw JSON.mismatch(name, object, "double");
        return result.doubleValue();
    }

    public double optDouble(String name) {
        return optDouble(name, Double.NaN);
    }

    public double optDouble(String name, double fallback) {
        Number result = JSON.toNumber(opt(name));
        return result != null ? result.doubleValue() : fallback;
    }

    public int getInt(String name) throws JSONException {
        Object object = get(name);
        Number result = JSON.toNumber(object);
        if (result == null) throw JSON.mismatch(name, object, "int");
        return result.intValue();
    }

    public int optInt(String name) {
        return optInt(name, 0);
    }

    public int optInt(String name, int fallback) {
        Number result = JSON.toNumber(opt(name));
        return result != null ? result.intValue() : fallback;
    }

    public long getLong(String name) throws JSONException {
        Object object = get(name);
        Number result = JSON.toNumber(object);
        if (result == null) throw JSON.mismatch(name, object, "long");
        return result.longValue();
    }

    public long optLong(String name) {
        return optLong(name, 0L);
    }

    public long optLong(String name, long fallback) {
        Number result = JSON.toNumber(opt(name));
        return result != null ? result.longValue() : fallback;
    }

    /** The value as text; numbers, booleans, objects and even null ("null") are converted. */
    public String getString(String name) throws JSONException {
        Object object = get(name);
        String result = object.toString();
        if (result == null) throw JSON.mismatch(name, object, "String");
        return result;
    }

    public String optString(String name) {
        return optString(name, "");
    }

    public String optString(String name, String fallback) {
        String result = JSON.toString(opt(name));
        return result != null ? result : fallback;
    }

    public JSONArray getJSONArray(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof JSONArray) return (JSONArray) object;
        throw JSON.mismatch(name, object, "JSONArray");
    }

    public JSONArray optJSONArray(String name) {
        Object object = opt(name);
        return object instanceof JSONArray ? (JSONArray) object : null;
    }

    public JSONObject getJSONObject(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof JSONObject) return (JSONObject) object;
        throw JSON.mismatch(name, object, "JSONObject");
    }

    public JSONObject optJSONObject(String name) {
        Object object = opt(name);
        return object instanceof JSONObject ? (JSONObject) object : null;
    }

    public Iterator<String> keys() {
        return nameValuePairs.keySet().iterator();
    }

    public JSONArray names() {
        return nameValuePairs.isEmpty() ? null : new JSONArray(new ArrayList<>(nameValuePairs.keySet()));
    }

    /** The values of the names, null where there is none; null without names. */
    public JSONArray toJSONArray(JSONArray names) throws JSONException {
        if (names == null || names.length() == 0) {
            return null;
        }
        JSONArray result = new JSONArray();
        for (int i = 0; i < names.length(); i++) {
            result.put(opt(JSON.toString(names.opt(i))));
        }
        return result;
    }

    void writeTo(JSONStringer writer) throws JSONException {
        writer.object();
        for (Map.Entry<String, Object> entry : nameValuePairs.entrySet()) {
            writer.key(entry.getKey()).value(entry.getValue());
        }
        writer.endObject();
    }

    /** The JSON text, or null if a value cannot be written (a number that is not finite). */
    @Override
    public String toString() {
        try {
            JSONStringer writer = new JSONStringer();
            writeTo(writer);
            return writer.toString();
        } catch (JSONException e) {
            return null;
        }
    }

    public String toString(int indentSpaces) throws JSONException {
        JSONStringer writer = new JSONStringer(indentSpaces);
        writeTo(writer);
        return writer.toString();
    }

    public static String quote(String data) {
        if (data == null) {
            return "\"\"";
        }
        StringBuilder out = new StringBuilder(data.length() + 2);
        JSONStringer.quoteTo(out, data);
        return out.toString();
    }

    public static String numberToString(Number number) throws JSONException {
        if (number == null) {
            throw new JSONException("Number must be non-null");
        }
        double value = JSON.checkDouble(number.doubleValue());
        if (value == 0 && number instanceof Double && 1 / value < 0) {
            return "-0";
        }
        long whole = number.longValue();
        return value == (double) whole ? Long.toString(whole) : number.toString();
    }

    /**
     * The value as something JSON can hold: null becomes NULL, collections, arrays and maps become
     * JSONArray and JSONObject, other java.* objects their text. Null for anything else.
     */
    @SuppressWarnings("rawtypes")
    public static Object wrap(Object o) {
        if (o == null) {
            return NULL;
        }
        if (o instanceof JSONArray || o instanceof JSONObject || o == NULL) {
            return o;
        }
        try {
            if (o instanceof Collection) {
                return new JSONArray((Collection) o);
            }
            if (o.getClass().isArray()) {
                return new JSONArray(o);
            }
            if (o instanceof Map) {
                return new JSONObject((Map) o);
            }
            if (o instanceof String || o instanceof Boolean || o instanceof Character
                    || o instanceof Integer || o instanceof Long || o instanceof Double
                    || o instanceof Float || o instanceof Short || o instanceof Byte) {
                return o;
            }
            if (o.getClass().getName().startsWith("java.")) {
                return o.toString();
            }
        } catch (Exception e) {
            // Not something JSON can hold.
        }
        return null;
    }
}
