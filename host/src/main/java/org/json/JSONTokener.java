// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONTokener. It accepts and refuses the same texts and
// yields the same values as Android's class: comments, single quotes, "=" and ";" as separators,
// unquoted words, octal and hexadecimal numbers, and null for what is missing between two commas of
// an array.
package org.json;

public class JSONTokener {

    private static final int END = -1;

    private final String in;
    private int pos;

    public JSONTokener(String in) {
        this.in = in != null && in.startsWith("\ufeff") ? in.substring(1) : in;
    }

    public Object nextValue() throws JSONException {
        int c = nextCleanInternal();
        switch (c) {
            case END:
                throw syntaxError("End of input");
            case '{':
                return readObject();
            case '[':
                return readArray();
            case '"':
            case '\'':
                return nextString((char) c);
            default:
                pos--;
                return readLiteral();
        }
    }

    private JSONObject readObject() throws JSONException {
        JSONObject result = new JSONObject();
        int first = nextCleanInternal();
        if (first == '}') {
            return result;
        }
        if (first != END) {
            pos--;
        }
        while (true) {
            Object name = nextValue();
            if (!(name instanceof String)) {
                throw syntaxError("Names must be strings, but " + name + " is of type " + name.getClass().getName());
            }
            int separator = nextCleanInternal();
            if (separator != ':' && separator != '=') {
                throw syntaxError("Expected ':' after " + name);
            }
            if (pos < in.length() && in.charAt(pos) == '>') {
                pos++;
            }
            result.put((String) name, nextValue());
            int next = nextCleanInternal();
            if (next == '}') {
                return result;
            }
            if (next != ',' && next != ';') {
                throw syntaxError("Unterminated object");
            }
        }
    }

    private JSONArray readArray() throws JSONException {
        JSONArray result = new JSONArray();
        boolean afterSeparator = false;
        while (true) {
            int c = nextCleanInternal();
            if (c == END) {
                throw syntaxError("Unterminated array");
            }
            if (c == ']') {
                if (afterSeparator) {
                    result.put((Object) null);
                }
                return result;
            }
            afterSeparator = true;
            if (c == ',' || c == ';') {
                result.put((Object) null);
                continue;
            }
            pos--;
            result.put(nextValue());
            c = nextCleanInternal();
            if (c == ']') {
                return result;
            }
            if (c != ',' && c != ';') {
                throw syntaxError("Unterminated array");
            }
        }
    }

    /** An unquoted word: null, true, false, a number, or else text. */
    private Object readLiteral() throws JSONException {
        String literal = readTo("{}[]/\\:,=;# \t\f");
        if (literal.isEmpty()) {
            throw syntaxError("Expected literal value");
        }
        if ("null".equalsIgnoreCase(literal)) {
            return JSONObject.NULL;
        }
        if ("true".equalsIgnoreCase(literal)) {
            return Boolean.TRUE;
        }
        if ("false".equalsIgnoreCase(literal)) {
            return Boolean.FALSE;
        }
        if (literal.indexOf('.') < 0) {
            try {
                long value;
                if (literal.startsWith("0x") || literal.startsWith("0X")) {
                    value = Long.parseLong(literal.substring(2), 16);
                } else if (literal.length() > 1 && literal.charAt(0) == '0') {
                    value = Long.parseLong(literal.substring(1), 8);
                } else {
                    value = Long.parseLong(literal);
                }
                if (value == (int) value) {
                    return (int) value;
                }
                return value;
            } catch (NumberFormatException e) {
                // Perhaps a double.
            }
        }
        try {
            return Double.valueOf(literal);
        } catch (NumberFormatException e) {
            return literal;
        }
    }

    /** The next character that is neither white space nor in a comment, or END. */
    private int nextCleanInternal() throws JSONException {
        while (pos < in.length()) {
            char c = in.charAt(pos++);
            switch (c) {
                case '\t':
                case '\n':
                case '\r':
                case ' ':
                    continue;
                case '#':
                    skipLine();
                    continue;
                case '/':
                    char peek = pos < in.length() ? in.charAt(pos) : 0;
                    if (peek == '/') {
                        pos++;
                        skipLine();
                        continue;
                    }
                    if (peek == '*') {
                        pos++;
                        int end = in.indexOf("*/", pos);
                        if (end < 0) {
                            throw syntaxError("Unterminated comment");
                        }
                        pos = end + 2;
                        continue;
                    }
                    return c;
                default:
                    return c;
            }
        }
        return END;
    }

    private void skipLine() {
        while (pos < in.length()) {
            char c = in.charAt(pos++);
            if (c == '\n' || c == '\r') {
                return;
            }
        }
    }

    /** The text up to (without) the end of the line or one of the characters. */
    private String readTo(String excluded) {
        int start = pos;
        while (pos < in.length()) {
            char c = in.charAt(pos);
            if (c == '\r' || c == '\n' || excluded.indexOf(c) >= 0) {
                break;
            }
            pos++;
        }
        return in.substring(start, pos);
    }

    public String nextString(char quote) throws JSONException {
        StringBuilder sb = null;
        int start = pos;
        while (pos < in.length()) {
            char c = in.charAt(pos++);
            if (c == quote) {
                if (sb == null) {
                    return in.substring(start, pos - 1);
                }
                return sb.append(in, start, pos - 1).toString();
            }
            if (c == '\\') {
                if (pos == in.length()) {
                    throw syntaxError("Unterminated escape sequence");
                }
                if (sb == null) {
                    sb = new StringBuilder();
                }
                sb.append(in, start, pos - 1).append(readEscaped());
                start = pos;
            }
        }
        throw syntaxError("Unterminated string");
    }

    private char readEscaped() throws JSONException {
        char c = in.charAt(pos++);
        switch (c) {
            case 'u':
                if (pos + 4 > in.length()) {
                    throw syntaxError("Unterminated escape sequence");
                }
                String hex = in.substring(pos, pos + 4);
                pos += 4;
                try {
                    return (char) Integer.parseInt(hex, 16);
                } catch (NumberFormatException e) {
                    throw syntaxError("Invalid escape sequence: " + hex);
                }
            case 't':
                return '\t';
            case 'b':
                return '\b';
            case 'n':
                return '\n';
            case 'f':
                return '\f';
            case 'r':
                return '\r';
            default:
                return c;
        }
    }

    public boolean more() {
        return pos < in.length();
    }

    /** The next character, or '\0' at the end. */
    public char next() {
        return pos < in.length() ? in.charAt(pos++) : '\0';
    }

    public char next(char expected) throws JSONException {
        char actual = next();
        if (actual != expected) {
            throw syntaxError("Expected " + expected + " but was " + actual);
        }
        return actual;
    }

    public String next(int length) throws JSONException {
        if (pos + length > in.length()) {
            throw syntaxError(length + " is out of bounds");
        }
        String result = in.substring(pos, pos + length);
        pos += length;
        return result;
    }

    /** The next character outside white space and comments, or '\0' at the end. */
    public char nextClean() throws JSONException {
        int c = nextCleanInternal();
        return c == END ? '\0' : (char) c;
    }

    public String nextTo(String excluded) {
        if (excluded == null) {
            throw new NullPointerException("excluded == null");
        }
        return readTo(excluded).trim();
    }

    public String nextTo(char excluded) {
        return readTo(String.valueOf(excluded)).trim();
    }

    public void skipPast(String text) {
        int index = in.indexOf(text, pos);
        pos = index < 0 ? in.length() : index + text.length();
    }

    /** Moves to the character and returns it, or stays and returns '\0' if there is none. */
    public char skipTo(char to) {
        int index = in.indexOf(to, pos);
        if (index < 0) {
            return '\0';
        }
        pos = index;
        return to;
    }

    public void back() {
        if (pos > 0) {
            pos--;
        }
    }

    public JSONException syntaxError(String message) {
        return new JSONException(message + this);
    }

    @Override
    public String toString() {
        return " at character " + pos + " of " + in;
    }

    /** The value of a hexadecimal digit, or -1. */
    public static int dehexchar(char c) {
        if (c >= '0' && c <= '9') {
            return c - '0';
        }
        if (c >= 'A' && c <= 'F') {
            return c - 'A' + 10;
        }
        if (c >= 'a' && c <= 'f') {
            return c - 'a' + 10;
        }
        return -1;
    }
}
