// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONObject.
package org.json;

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
        public String toString() {
            return "null";
        }
    };

    private final Map<String, Object> nameValuePairs = new LinkedHashMap<>();

    public JSONObject() {
    }

    public JSONObject(Map<?, ?> copyFrom) throws JSONException {
        for (Map.Entry<?, ?> entry : copyFrom.entrySet()) {
            put(entry.getKey().toString(), entry.getValue());
        }
    }

    public JSONObject(JSONObject copyFrom, String[] remove) {
        if (copyFrom != null) {
            nameValuePairs.putAll(copyFrom.nameValuePairs);
        }
        if (remove != null) {
            for (String name : remove) {
                nameValuePairs.remove(name);
            }
        }
    }

    public JSONObject(String json) throws JSONException {
        this(new JSONTokener(json));
    }

    public JSONObject(JSONTokener readFrom) throws JSONException {
        char c = readFrom.nextClean();
        if (c != '{') {
            throw readFrom.syntaxError("A JSONObject text must begin with '{'");
        }
        while (true) {
            c = readFrom.nextClean();
            if (c == '}') {
                return;
            }
            readFrom.back();
            Object keyObject = readFrom.nextValue();
            if (!(keyObject instanceof String)) {
                throw readFrom.syntaxError("Names must be strings, but got " + keyObject);
            }
            String name = (String) keyObject;
            char separator = readFrom.nextClean();
            if (separator == '=') {
                // Accept "=>" as well as "=" as the separator.
                try {
                    char peeked = readFrom.next();
                    if (peeked != '>') {
                        readFrom.back();
                    }
                } catch (JSONException e) {
                    // At the end of the input; nextValue below will report it.
                }
            } else if (separator != ':') {
                throw readFrom.syntaxError("Expected a ':' after a key");
            }
            Object value = readFrom.nextValue();
            nameValuePairs.put(name, value);
            c = readFrom.nextClean();
            if (c == '}') {
                return;
            }
            if (c != ',' && c != ';') {
                throw readFrom.syntaxError("Expected a ',' or '}'");
            }
        }
    }

    public int length() {
        return nameValuePairs.size();
    }

    public JSONObject put(String name, boolean value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        nameValuePairs.put(name, value);
        return this;
    }

    public JSONObject put(String name, double value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        testValidity(value);
        nameValuePairs.put(name, value);
        return this;
    }

    public JSONObject put(String name, int value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        nameValuePairs.put(name, value);
        return this;
    }

    public JSONObject put(String name, long value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        nameValuePairs.put(name, value);
        return this;
    }

    public JSONObject put(String name, Object value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        if (value == null) {
            nameValuePairs.remove(name);
            return this;
        }
        testValidity(value);
        nameValuePairs.put(name, wrap(value));
        return this;
    }

    public JSONObject putOpt(String name, Object value) throws JSONException {
        if (name == null || value == null) {
            return this;
        }
        return put(name, value);
    }

    public JSONObject accumulate(String name, Object value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        Object current = opt(name);
        if (current == null) {
            put(name, value);
        } else if (current instanceof JSONArray) {
            ((JSONArray) current).put(value);
        } else {
            put(name, new JSONArray().put(current).put(value));
        }
        return this;
    }

    public JSONObject append(String name, Object value) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        Object current = opt(name);
        if (current == null) {
            put(name, new JSONArray().put(value));
        } else if (current instanceof JSONArray) {
            ((JSONArray) current).put(value);
        } else {
            put(name, new JSONArray().put(current).put(value));
        }
        return this;
    }

    public JSONObject remove(String name) {
        nameValuePairs.remove(name);
        return this;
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
        if (object instanceof Boolean) {
            return (Boolean) object;
        } else if (object instanceof String) {
            return stringToBoolean((String) object);
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to boolean");
    }

    public double getDouble(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof Number) {
            return ((Number) object).doubleValue();
        } else if (object instanceof String) {
            return stringToDouble((String) object);
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to double");
    }

    public int getInt(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof Number) {
            return ((Number) object).intValue();
        } else if (object instanceof String) {
            return stringToInt((String) object);
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to int");
    }

    public long getLong(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof Number) {
            return ((Number) object).longValue();
        } else if (object instanceof String) {
            return stringToLong((String) object);
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to long");
    }

    public String getString(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof String) {
            return (String) object;
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to string");
    }

    public JSONArray getJSONArray(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof JSONArray) {
            return (JSONArray) object;
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to JSONArray");
    }

    public JSONObject getJSONObject(String name) throws JSONException {
        Object object = get(name);
        if (object instanceof JSONObject) {
            return (JSONObject) object;
        }
        throw new JSONException("Value " + object + " at " + name
                + " of type " + object.getClass().getName() + " cannot be converted to JSONObject");
    }

    public boolean optBoolean(String name) {
        return optBoolean(name, false);
    }

    public boolean optBoolean(String name, boolean fallback) {
        Object object = opt(name);
        if (object != null) {
            try {
                return getBoolean(name);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public double optDouble(String name) {
        return optDouble(name, 0.0);
    }

    public double optDouble(String name, double fallback) {
        Object object = opt(name);
        if (object != null) {
            try {
                return getDouble(name);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public int optInt(String name) {
        return optInt(name, 0);
    }

    public int optInt(String name, int fallback) {
        Object object = opt(name);
        if (object != null) {
            try {
                return getInt(name);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public long optLong(String name) {
        return optLong(name, 0L);
    }

    public long optLong(String name, long fallback) {
        Object object = opt(name);
        if (object != null) {
            try {
                return getLong(name);
            } catch (JSONException ignored) {
            }
        }
        return fallback;
    }

    public String optString(String name) {
        return optString(name, "");
    }

    public String optString(String name, String fallback) {
        Object object = opt(name);
        if (object != null) {
            return String.valueOf(object);
        }
        return fallback;
    }

    public JSONArray optJSONArray(String name) {
        Object object = opt(name);
        return object instanceof JSONArray ? (JSONArray) object : null;
    }

    public JSONObject optJSONObject(String name) {
        Object object = opt(name);
        return object instanceof JSONObject ? (JSONObject) object : null;
    }

    public Iterator<String> keys() {
        return nameValuePairs.keySet().iterator();
    }

    public JSONArray names() {
        JSONArray result = new JSONArray();
        for (String name : nameValuePairs.keySet()) {
            result.put(name);
        }
        return result.length() == 0 ? null : result;
    }

    public JSONArray toJSONArray(JSONArray names) throws JSONException {
        if (names == null) {
            return null;
        }
        JSONArray result = new JSONArray();
        for (int i = 0; i < names.length(); i++) {
            result.put(opt(names.getString(i)));
        }
        return result;
    }

    void writeTo(JSONStringer writer) throws JSONException {
        writer.object();
        for (Map.Entry<String, Object> entry : nameValuePairs.entrySet()) {
            writer.key(entry.getKey());
            writer.value(entry.getValue());
        }
        writer.endObject();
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

    public static String quote(String string) {
        if (string == null) {
            return "\"\"";
        }
        StringBuilder sb = new StringBuilder(string.length() + 2);
        sb.append('"');
        for (int i = 0; i < string.length(); i++) {
            char c = string.charAt(i);
            switch (c) {
                case '"':
                    sb.append("\\\"");
                    break;
                case '\\':
                    sb.append("\\\\");
                    break;
                case '/':
                    sb.append("\\/");
                    break;
                case '\b':
                    sb.append("\\b");
                    break;
                case '\f':
                    sb.append("\\f");
                    break;
                case '\n':
                    sb.append("\\n");
                    break;
                case '\r':
                    sb.append("\\r");
                    break;
                case '\t':
                    sb.append("\\t");
                    break;
                case '\u2028':
                    sb.append("\\u2028");
                    break;
                case '\u2029':
                    sb.append("\\u2029");
                    break;
                default:
                    if (c < 0x20) {
                        sb.append(String.format("\\u%04x", (int) c));
                    } else {
                        sb.append(c);
                    }
                    break;
            }
        }
        sb.append('"');
        return sb.toString();
    }

    public static String numberToString(Number number) throws JSONException {
        if (number == null) {
            throw new JSONException("Null input");
        }
        double dvalue = number.doubleValue();
        if (Double.isNaN(dvalue) || Double.isInfinite(dvalue)) {
            throw new JSONException("Forbidden lite. " + number + " is not finite!");
        }
        if (number instanceof Integer || number instanceof Long
                || number instanceof Byte || number instanceof Short) {
            return number.toString();
        }
        if (dvalue == (long) dvalue) {
            return Long.toString((long) dvalue);
        }
        return Double.toString(dvalue);
    }

    public static Object wrap(Object o) {
        if (o == null || o == NULL) {
            return NULL;
        }
        if (o instanceof JSONObject || o instanceof JSONArray
                || o instanceof Boolean || o instanceof Number
                || o instanceof String) {
            return o;
        }
        try {
            if (o instanceof Map) {
                return new JSONObject((Map<?, ?>) o);
            }
            if (o instanceof Collection) {
                return new JSONArray((Collection<?>) o);
            }
            if (o.getClass().isArray()) {
                return new JSONArray(o);
            }
        } catch (JSONException e) {
            return o.toString();
        }
        return o.toString();
    }

    static boolean testValidity(Object o) throws JSONException {
        if (o instanceof Float) {
            Float f = (Float) o;
            if (f.isNaN() || f.isInfinite()) {
                throw new JSONException("Forbidden lite. " + f + " is not finite!");
            }
        } else if (o instanceof Double) {
            Double d = (Double) o;
            if (d.isNaN() || d.isInfinite()) {
                throw new JSONException("Forbidden lite. " + d + " is not finite!");
            }
        }
        return true;
    }

    static Object stringToValue(String string) {
        if (string.equals("")) {
            return string;
        } else if (string.equalsIgnoreCase("true")) {
            return Boolean.TRUE;
        } else if (string.equalsIgnoreCase("false")) {
            return Boolean.FALSE;
        } else if (string.equalsIgnoreCase("null")) {
            return NULL;
        }
        char initial = string.charAt(0);
        if ((initial >= '0' && initial <= '9') || initial == '-') {
            if (string.equals("0") || string.equals("-0")) {
                return Integer.valueOf(0);
            }
            try {
                return Integer.decode(string);
            } catch (NumberFormatException ignored) {
            }
            try {
                return Long.decode(string);
            } catch (NumberFormatException ignored) {
            }
            try {
                Double d = Double.valueOf(string);
                if (d.isNaN() || d.isInfinite()) {
                    throw new NumberFormatException("Not finite! " + string);
                }
                return d;
            } catch (NumberFormatException ignored) {
            }
        }
        return string;
    }

    static boolean stringToBoolean(String string) throws JSONException {
        if ("true".equalsIgnoreCase(string)) {
            return true;
        } else if ("false".equalsIgnoreCase(string)) {
            return false;
        }
        throw new JSONException("\"" + string + "\" is not a boolean");
    }

    static int stringToInt(String string) throws JSONException {
        try {
            try {
                return Integer.parseInt(string);
            } catch (NumberFormatException e) {
                return (int) Double.parseDouble(string);
            }
        } catch (NumberFormatException e) {
            throw new JSONException("\"" + string + "\" is not an int", e);
        }
    }

    static long stringToLong(String string) throws JSONException {
        try {
            try {
                return Long.parseLong(string);
            } catch (NumberFormatException e) {
                return (long) Double.parseDouble(string);
            }
        } catch (NumberFormatException e) {
            throw new JSONException("\"" + string + "\" is not a long", e);
        }
    }

    static double stringToDouble(String string) throws JSONException {
        try {
            double value = Double.parseDouble(string);
            if (Double.isNaN(value) || Double.isInfinite(value)) {
                throw new JSONException("\"" + string + "\" is not a finite number");
            }
            return value;
        } catch (NumberFormatException e) {
            throw new JSONException("\"" + string + "\" is not a double", e);
        }
    }

    static String valueToString(Object value, int indentSpaces) throws JSONException {
        if (value == null || value == NULL) {
            return "null";
        }
        if (value instanceof String) {
            return quote((String) value);
        }
        if (value instanceof Number) {
            return numberToString((Number) value);
        }
        if (value instanceof Boolean) {
            return value.toString();
        }
        if (value instanceof JSONObject) {
            return ((JSONObject) value).toString(indentSpaces);
        }
        if (value instanceof JSONArray) {
            return ((JSONArray) value).toString(indentSpaces);
        }
        if (value instanceof Map) {
            return new JSONObject((Map<?, ?>) value).toString(indentSpaces);
        }
        if (value instanceof Collection) {
            return new JSONArray((Collection<?>) value).toString(indentSpaces);
        }
        if (value.getClass().isArray()) {
            return new JSONArray(value).toString(indentSpaces);
        }
        return value.toString();
    }
}
