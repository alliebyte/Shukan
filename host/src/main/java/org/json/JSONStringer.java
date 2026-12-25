// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONStringer. It writes the same text as Android's class:
// "/" is escaped, whole doubles have no fraction, and objects of other types are written as strings.
package org.json;

import java.util.Arrays;

public class JSONStringer {
    // What the innermost open bracket holds so far.
    private static final char EMPTY_ARRAY = '[';
    private static final char ARRAY = ']';
    private static final char EMPTY_OBJECT = '{';
    private static final char OBJECT = '}';
    private static final char KEY_WITHOUT_VALUE = ':';
    /** Values with nothing around or between them (JSONArray.join). */
    private static final char LOOSE = ' ';

    private final StringBuilder out = new StringBuilder();
    private char[] stack = new char[8];
    private int depth;
    /** Null writes everything on one line; an empty text still breaks lines. */
    private final String indent;

    public JSONStringer() {
        indent = null;
    }

    JSONStringer(int indentSpaces) {
        indent = " ".repeat(indentSpaces);
    }

    static JSONStringer loose() throws JSONException {
        JSONStringer writer = new JSONStringer();
        writer.push(LOOSE);
        return writer;
    }

    /** Text between loose values. */
    void raw(String text) {
        out.append(text);
    }

    String written() {
        return out.toString();
    }

    public JSONStringer array() throws JSONException {
        return open(EMPTY_ARRAY);
    }

    public JSONStringer endArray() throws JSONException {
        return close(EMPTY_ARRAY, ARRAY);
    }

    public JSONStringer object() throws JSONException {
        return open(EMPTY_OBJECT);
    }

    public JSONStringer endObject() throws JSONException {
        return close(EMPTY_OBJECT, OBJECT);
    }

    private JSONStringer open(char bracket) throws JSONException {
        if (depth == 0) {
            if (out.length() > 0) {
                throw new JSONException("Nesting problem: multiple top-level roots");
            }
        } else {
            beforeValue();
        }
        push(bracket);
        out.append(bracket);
        return this;
    }

    private JSONStringer close(char empty, char filled) throws JSONException {
        char top = top();
        if (top != empty && top != filled) {
            throw new JSONException("Nesting problem");
        }
        depth--;
        if (top == filled) {
            newline();
        }
        out.append(filled);
        return this;
    }

    private void push(char state) {
        if (depth == stack.length) {
            stack = Arrays.copyOf(stack, depth * 2);
        }
        stack[depth++] = state;
    }

    private char top() throws JSONException {
        if (depth == 0) {
            throw new JSONException("Nesting problem");
        }
        return stack[depth - 1];
    }

    private void newline() {
        if (indent == null) {
            return;
        }
        out.append('\n');
        for (int i = 0; i < depth; i++) {
            out.append(indent);
        }
    }

    public JSONStringer key(String name) throws JSONException {
        if (name == null) {
            throw new JSONException("Names must be non-null");
        }
        char top = top();
        if (top == OBJECT) {
            out.append(',');
        } else if (top != EMPTY_OBJECT) {
            throw new JSONException("Nesting problem");
        }
        newline();
        stack[depth - 1] = KEY_WITHOUT_VALUE;
        quoteTo(out, name);
        return this;
    }

    private void beforeValue() throws JSONException {
        switch (top()) {
            case EMPTY_ARRAY:
                stack[depth - 1] = ARRAY;
                newline();
                break;
            case ARRAY:
                out.append(',');
                newline();
                break;
            case KEY_WITHOUT_VALUE:
                out.append(indent == null ? ":" : ": ");
                stack[depth - 1] = OBJECT;
                break;
            case LOOSE:
                break;
            default:
                throw new JSONException("Nesting problem");
        }
    }

    public JSONStringer value(boolean value) throws JSONException {
        beforeValue();
        out.append(value);
        return this;
    }

    public JSONStringer value(double value) throws JSONException {
        beforeValue();
        out.append(JSONObject.numberToString(value));
        return this;
    }

    public JSONStringer value(long value) throws JSONException {
        beforeValue();
        out.append(value);
        return this;
    }

    public JSONStringer value(Object value) throws JSONException {
        top();
        if (value instanceof JSONObject) {
            ((JSONObject) value).writeTo(this);
            return this;
        }
        if (value instanceof JSONArray) {
            ((JSONArray) value).writeTo(this);
            return this;
        }
        beforeValue();
        if (value == null || value == JSONObject.NULL || value instanceof Boolean) {
            out.append(value);
        } else if (value instanceof Number) {
            out.append(JSONObject.numberToString((Number) value));
        } else {
            quoteTo(out, value.toString());
        }
        return this;
    }

    static void quoteTo(StringBuilder out, String text) {
        out.append('"');
        int start = 0;
        int length = text.length();
        for (int i = 0; i < length; i++) {
            char c = text.charAt(i);
            if (c >= ' ' && c != '"' && c != '\\' && c != '/') {
                continue;
            }
            out.append(text, start, i).append('\\');
            start = i + 1;
            switch (c) {
                case '\t':
                    out.append('t');
                    break;
                case '\b':
                    out.append('b');
                    break;
                case '\n':
                    out.append('n');
                    break;
                case '\r':
                    out.append('r');
                    break;
                case '\f':
                    out.append('f');
                    break;
                default:
                    if (c < ' ') {
                        out.append(c < 0x10 ? "u000" : "u00").append(Integer.toHexString(c));
                    } else {
                        out.append(c);
                    }
            }
        }
        out.append(text, start, length).append('"');
    }

    /** What was written so far, or null if that is nothing. */
    @Override
    public String toString() {
        return out.length() == 0 ? null : out.toString();
    }
}
