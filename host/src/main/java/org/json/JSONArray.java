// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONArray.
package org.json;

import java.lang.reflect.Array;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;

public class JSONArray {

    private final List<Object> values = new ArrayList<>();

    public JSONArray() {
    }

    public JSONArray(Collection<?> copyFrom) {
        this();
        for (Object o : copyFrom) {
            put(o);
        }
    }

    public JSONArray(Object array) throws JSONException {
        this();
        if (!array.getClass().isArray()) {
            throw new JSONException("Not an array: " + array.getClass());
        }
        int length = Array.getLength(array);
        for (int i = 0; i < length; i++) {
            put(Array.get(array, i));
        }
    }

    public JSONArray(String json) throws JSONException {
        this(new JSONTokener(json));
    }

    public JSONArray(JSONTokener readFrom) throws JSONException {
        char c = readFrom.nextClean();
        if (c != '[') {
            throw readFrom.syntaxError("A JSONArray text must begin with '['");
        }
        while (true) {
            c = readFrom.nextClean();
            if (c == ']') {
                return;
            }
            readFrom.back();
            values.add(readFrom.nextValue());
            c = readFrom.nextClean();
            if (c == ']') {
                return;
            }
            if (c != ',' && c != ';') {
                throw readFrom.syntaxError("Expected a ',' or ']'");
            }
        }
    }

    public int length() {
        return values.size();
    }

    public JSONArray put(boolean value) {
        values.add(value);
        return this;
    }

    public JSONArray put(double value) throws JSONException {
        JSONObject.testValidity(value);
        values.add(value);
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
        values.add(JSONObject.wrap(value));
        return this;
    }

    public JSONArray put(int index, boolean value) throws JSONException {
        return put(index, (Object) value);
    }

    public JSONArray put(int index, double value) throws JSONException {
        JSONObject.testValidity(value);
        return put(index, (Object) value);
    }

    public JSONArray put(int index, int value) throws JSONException {
        return put(index, (Object) value);
    }

    public JSONArray put(int index, long value) throws JSONException {
        return put(index, (Object) value);
    }

    public JSONArray put(int index, Object value) throws JSONException {
        if (index < 0) {
            throw new JSONException("index out of bounds: " + index);
        }
        while (values.size() <= index) {
            values.add(JSONObject.NULL);
        }
        values.set(index, JSONObject.wrap(value));
        return this;
    }

    public boolean isNull(int index) {
        Object object = opt(index);
        return object == null || object == JSONObject.NULL;
    }

    public Object get(int index) throws JSONException {
        Object object = opt(index);
        if (object == null) {
            throw new JSONException("No value at " + index);
        }
        return object;
    }

    public Object opt(int index) {
        if (index < 0 || index >= values.size()) {
            return null;
        }
        return values.get(index);
    }

    public Object remove(int index) {
        return values.remove(index);
    }

    public boolean getBoolean(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof Boolean) {
            return (Boolean) object;
        } else if (object instanceof String) {
            return JSONObject.stringToBoolean((String) object);
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to boolean");
    }

    public double getDouble(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof Number) {
            return ((Number) object).doubleValue();
        } else if (object instanceof String) {
            return JSONObject.stringToDouble((String) object);
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to double");
    }

    public int getInt(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof Number) {
            return ((Number) object).intValue();
        } else if (object instanceof String) {
            return JSONObject.stringToInt((String) object);
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to int");
    }

    public long getLong(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof Number) {
            return ((Number) object).longValue();
        } else if (object instanceof String) {
            return JSONObject.stringToLong((String) object);
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to long");
    }

    public String getString(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof String) {
            return (String) object;
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to string");
    }

    public JSONArray getJSONArray(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof JSONArray) {
            return (JSONArray) object;
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to JSONArray");
    }

    public JSONObject getJSONObject(int index) throws JSONException {
        Object object = get(index);
        if (object instanceof JSONObject) {
            return (JSONObject) object;
        }
        throw new JSONException("Value " + object + " at " + index
                + " of type " + object.getClass().getName() + " cannot be converted to JSONObject");
    }

    public boolean optBoolean(int index) {
        return optBoolean(index, false);
    }

    public boolean optBoolean(int index, boolean fallback) {
        Object object = opt(index);
        if (object != null) {
            try {
                return getBoolean(index);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public double optDouble(int index) {
        return optDouble(index, 0.0);
    }

    public double optDouble(int index, double fallback) {
        Object object = opt(index);
        if (object != null) {
            try {
                return getDouble(index);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public int optInt(int index) {
        return optInt(index, 0);
    }

    public int optInt(int index, int fallback) {
        Object object = opt(index);
        if (object != null) {
            try {
                return getInt(index);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public long optLong(int index) {
        return optLong(index, 0L);
    }

    public long optLong(int index, long fallback) {
        Object object = opt(index);
        if (object != null) {
            try {
                return getLong(index);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public String optString(int index) {
        return optString(index, "");
    }

    public String optString(int index, String fallback) {
        Object object = opt(index);
        if (object != null) {
            return String.valueOf(object);
        }
        return fallback;
    }

    public JSONArray optJSONArray(int index) {
        Object object = opt(index);
        return object instanceof JSONArray ? (JSONArray) object : null;
    }

    public JSONObject optJSONObject(int index) {
        Object object = opt(index);
        return object instanceof JSONObject ? (JSONObject) object : null;
    }

    public String join(String separator) throws JSONException {
        StringBuilder result = new StringBuilder();
        for (int i = 0; i < length(); i++) {
            if (i > 0) {
                result.append(separator);
            }
            result.append(JSONObject.valueToString(get(i), 0));
        }
        return result.toString();
    }

    public JSONObject toJSONObject(JSONArray names) throws JSONException {
        if (names == null) {
            return null;
        }
        JSONObject result = new JSONObject();
        for (int i = 0; i < length(); i++) {
            Object value = opt(i);
            if (value != null) {
                result.put(names.getString(i), value);
            }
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
        if (indentSpaces <= 0) {
            return toString();
        }
        JSONStringer writer = new JSONStringer(indentSpaces);
        writeTo(writer);
        return writer.toString();
    }

    @Override
    public boolean equals(Object o) {
        return o instanceof JSONArray && values.equals(((JSONArray) o).values);
    }

    @Override
    public int hashCode() {
        return values.hashCode();
    }
}
