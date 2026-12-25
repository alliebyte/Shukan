// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONArray. It answers as Android's class does: a null put
// here stays null (get refuses it, optString falls back), other values are kept as they are.
package org.json;

import java.lang.reflect.Array;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;

public class JSONArray {

    private final List<Object> values;

    public JSONArray() {
        values = new ArrayList<>();
    }

    @SuppressWarnings("rawtypes")
    public JSONArray(Collection copyFrom) {
        this();
        if (copyFrom != null) {
            for (Object o : copyFrom) {
                values.add(JSONObject.wrap(o));
            }
        }
    }

    public JSONArray(Object array) throws JSONException {
        this();
        if (!array.getClass().isArray()) {
            throw new JSONException("Not a primitive array: " + array.getClass());
        }
        int length = Array.getLength(array);
        for (int i = 0; i < length; i++) {
            values.add(JSONObject.wrap(Array.get(array, i)));
        }
    }

    public JSONArray(String json) throws JSONException {
        this(new JSONTokener(json));
    }

    public JSONArray(JSONTokener readFrom) throws JSONException {
        Object object = readFrom.nextValue();
        if (!(object instanceof JSONArray)) {
            throw JSON.mismatch(object, "JSONArray");
        }
        values = ((JSONArray) object).values;
    }

    public int length() {
        return values.size();
    }

    public JSONArray put(boolean value) {
        values.add(value);
        return this;
    }

    public JSONArray put(double value) throws JSONException {
        values.add(JSON.checkDouble(value));
        return this;
    }

    public JSONArray put(int value) {
        values.add(value);
        return this;
    }

    public JSONArray put(long value) {
        values.add(value);
        return this;
    }

    public JSONArray put(Object value) {
        values.add(value);
        return this;
    }

    void checkedPut(Object value) throws JSONException {
        JSON.checkNumber(value);
        values.add(value);
    }

    public JSONArray put(int index, boolean value) throws JSONException {
        return put(index, (Object) value);
    }

    public JSONArray put(int index, double value) throws JSONException {
        return put(index, (Object) value);
    }

    public JSONArray put(int index, int value) throws JSONException {
        return put(index, (Object) value);
    }

    public JSONArray put(int index, long value) throws JSONException {
        return put(index, (Object) value);
    }

    /** Sets the value at the index, filling up with nulls if the array is shorter. */
    public JSONArray put(int index, Object value) throws JSONException {
        JSON.checkNumber(value);
        while (values.size() <= index) {
            values.add(null);
        }
        values.set(index, value);
        return this;
    }

    public boolean isNull(int index) {
        Object object = opt(index);
        return object == null || object == JSONObject.NULL;
    }

    public Object get(int index) throws JSONException {
        if (index < 0 || index >= values.size()) {
            throw new JSONException("Index " + index + " out of range [0.." + values.size() + ")");
        }
        Object object = values.get(index);
        if (object == null) {
            throw new JSONException("Value at " + index + " is null.");
        }
        return object;
    }

    public Object opt(int index) {
        return index < 0 || index >= values.size() ? null : values.get(index);
    }

    /** Returns the value that was there, or null if the index is out of range. */
    public Object remove(int index) {
        return index < 0 || index >= values.size() ? null : values.remove(index);
    }

    public boolean getBoolean(int index) throws JSONException {
        Object object = get(index);
        Boolean result = JSON.toBoolean(object);
        if (result == null) throw JSON.mismatch(index, object, "boolean");
        return result;
    }

    public boolean optBoolean(int index) {
        return optBoolean(index, false);
    }

    public boolean optBoolean(int index, boolean fallback) {
        Boolean result = JSON.toBoolean(opt(index));
        return result != null ? result : fallback;
    }

    public double getDouble(int index) throws JSONException {
        Object object = get(index);
        Number result = JSON.toNumber(object);
        if (result == null) throw JSON.mismatch(index, object, "double");
        return result.doubleValue();
    }

    public double optDouble(int index) {
        return optDouble(index, Double.NaN);
    }

    public double optDouble(int index, double fallback) {
        Number result = JSON.toNumber(opt(index));
        return result != null ? result.doubleValue() : fallback;
    }

    public int getInt(int index) throws JSONException {
        Object object = get(index);
        Number result = JSON.toNumber(object);
        if (result == null) throw JSON.mismatch(index, object, "int");
        return result.intValue();
    }

    public int optInt(int index) {
        return optInt(index, 0);
    }

    public int optInt(int index, int fallback) {
        Number result = JSON.toNumber(opt(index));
        return result != null ? result.intValue() : fallback;
    }

    public long getLong(int index) throws JSONException {
        Object object = get(index);
        Number result = JSON.toNumber(object);
        if (result == null) throw JSON.mismatch(index, object, "long");
        return result.longValue();
    }

    public long optLong(int index) {
        return optLong(index, 0L);
    }

    public long optLong(int index, long fallback) {
        Number result = JSON.toNumber(opt(index));
        return result != null ? result.longValue() : fallback;
    }

    /** The value as text; numbers, booleans, objects and even null ("null") are converted. */
    public String getString(int index) throws JSONException {
        Object object = get(index);
        String result = object.toString();
        if (result == null) throw JSON.mismatch(index, object, "String");
        return result;
    }

    public String optString(int index) {
        return optString(index, "");
    }

    public String optString(int index, String fallback) {
        String result = JSON.toString(opt(index));
        return result != null ? result : fallback;
    }

    public JSONArray getJSONArray(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof JSONArray) return (JSONArray) object;
        throw JSON.mismatch(index, object, "JSONArray");
    }

    public JSONArray optJSONArray(int index) {
        Object object = opt(index);
        return object instanceof JSONArray ? (JSONArray) object : null;
    }

    public JSONObject getJSONObject(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof JSONObject) return (JSONObject) object;
        throw JSON.mismatch(index, object, "JSONObject");
    }

    public JSONObject optJSONObject(int index) {
        Object object = opt(index);
        return object instanceof JSONObject ? (JSONObject) object : null;
    }

    /** The values as JSON text with the separator between them. */
    public String join(String separator) throws JSONException {
        JSONStringer writer = JSONStringer.loose();
        for (int i = 0; i < values.size(); i++) {
            if (i > 0) {
                writer.raw(separator);
            }
            writer.value(values.get(i));
        }
        return writer.written();
    }

    /** Pairs the names with the values as far as both go; null if there is no pair. */
    public JSONObject toJSONObject(JSONArray names) throws JSONException {
        int length = names == null ? 0 : Math.min(names.length(), values.size());
        if (length == 0) {
            return null;
        }
        JSONObject result = new JSONObject();
        for (int i = 0; i < length; i++) {
            result.put(JSON.toString(names.opt(i)), opt(i));
        }
        return result;
    }

    void writeTo(JSONStringer writer) throws JSONException {
        writer.array();
        for (Object value : values) {
            writer.value(value);
        }
        writer.endArray();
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

    @Override
    public boolean equals(Object o) {
        return o instanceof JSONArray && ((JSONArray) o).values.equals(values);
    }

    @Override
    public int hashCode() {
        return values.hashCode();
    }
}
