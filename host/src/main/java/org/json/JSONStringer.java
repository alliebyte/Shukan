// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONStringer.
package org.json;

import java.util.ArrayDeque;
import java.util.Collection;
import java.util.Deque;
import java.util.Map;

public class JSONStringer {

    private static final class Frame {
        final boolean object;
        int count;
        boolean expectingValue;

        Frame(boolean object) {
            this.object = object;
        }
    }

    private final StringBuilder out = new StringBuilder();
    private final Deque<Frame> stack = new ArrayDeque<>();
    private final int indentFactor;
    private boolean closed;

    public JSONStringer() {
        this.indentFactor = 0;
    }

    JSONStringer(int indentSpaces) {
        this.indentFactor = Math.max(0, indentSpaces);
    }

    private void indent(int level) {
        for (int i = 0; i < indentFactor * level; i++) {
            out.append(' ');
        }
    }

    private void beforeValue() throws JSONException {
        if (stack.isEmpty()) {
            if (closed) {
                throw new JSONException("JSON document must contain exactly one top-level value");
            }
            closed = true;
            return;
        }
        Frame frame = stack.peek();
        if (frame.object) {
            if (!frame.expectingValue) {
                throw new JSONException("Object values must be preceded by a key");
            }
            out.append(indentFactor > 0 ? ": " : ":");
            frame.expectingValue = false;
        } else {
            if (frame.count > 0) {
                out.append(',');
            }
            if (indentFactor > 0) {
                out.append('\n');
                indent(stack.size());
            }
            frame.count++;
        }
    }

    private JSONStringer rawValue(String value) throws JSONException {
        beforeValue();
        out.append(value);
        return this;
    }

    private JSONStringer open(boolean object) throws JSONException {
        beforeValue();
        stack.push(new Frame(object));
        out.append(object ? '{' : '[');
        return this;
    }

    private JSONStringer close(boolean object) throws JSONException {
        Frame frame = stack.peek();
        if (frame == null || frame.object != object) {
            throw new JSONException(object
                    ? "End object without a matching 'object'"
                    : "End array without a matching 'array'");
        }
        if (frame.object && frame.expectingValue) {
            throw new JSONException("Object key without a value");
        }
        stack.pop();
        if (frame.count > 0 && indentFactor > 0) {
            out.append('\n');
            indent(stack.size());
        }
        out.append(object ? '}' : ']');
        return this;
    }

    public JSONStringer array() throws JSONException {
        return open(false);
    }

    public JSONStringer endArray() throws JSONException {
        return close(false);
    }

    public JSONStringer object() throws JSONException {
        return open(true);
    }

    public JSONStringer endObject() throws JSONException {
        return close(true);
    }

    public JSONStringer key(String name) throws JSONException {
        if (name == null) {
            throw new JSONException("Null name");
        }
        Frame frame = stack.peek();
        if (frame == null || !frame.object || frame.expectingValue) {
            throw new JSONException("Keys must be written inside an object");
        }
        if (frame.count > 0) {
            out.append(',');
        }
        if (indentFactor > 0) {
            out.append('\n');
            indent(stack.size());
        }
        out.append(JSONObject.quote(name));
        frame.expectingValue = true;
        frame.count++;
        return this;
    }

    public JSONStringer value(boolean value) throws JSONException {
        return rawValue(value ? "true" : "false");
    }

    public JSONStringer value(double value) throws JSONException {
        return rawValue(JSONObject.numberToString(Double.valueOf(value)));
    }

    public JSONStringer value(long value) throws JSONException {
        return rawValue(Long.toString(value));
    }

    public JSONStringer value(Object value) throws JSONException {
        if (value == null || value == JSONObject.NULL) {
            return rawValue("null");
        }
        if (value instanceof Number) {
            return rawValue(JSONObject.numberToString((Number) value));
        }
        if (value instanceof Boolean) {
            return rawValue(value.toString());
        }
        if (value instanceof JSONObject) {
            ((JSONObject) value).writeTo(this);
            return this;
        }
        if (value instanceof JSONArray) {
            ((JSONArray) value).writeTo(this);
            return this;
        }
        if (value instanceof Map) {
            new JSONObject((Map<?, ?>) value).writeTo(this);
            return this;
        }
        if (value instanceof Collection) {
            new JSONArray((Collection<?>) value).writeTo(this);
            return this;
        }
        if (value.getClass().isArray()) {
            new JSONArray(value).writeTo(this);
            return this;
        }
        return rawValue(JSONObject.quote(value.toString()));
    }

    @Override
    public String toString() {
        return out.toString();
    }
}
