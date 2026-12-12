// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONTokener.
package org.json;

public class JSONTokener {

    private final String in;
    private int pos;

    public JSONTokener(String in) {
        this.in = in;
    }

    public void back() {
        if (pos > 0) {
            pos--;
        }
    }

    public boolean more() {
        try {
            nextClean();
            back();
            return true;
        } catch (JSONException e) {
            return false;
        }
    }

    public char next() throws JSONException {
        if (pos < in.length()) {
            return in.charAt(pos++);
        }
        throw syntaxError("End of input at character " + pos);
    }

    public char next(char expect) throws JSONException {
        char actual = nextClean();
        if (actual != expect) {
            throw syntaxError("Expected '" + expect + "' and instead saw '" + actual + "'");
        }
        return actual;
    }

    public String next(int count) throws JSONException {
        if (count < 0 || pos + count > in.length()) {
            throw syntaxError("Expected " + count + " characters, but only "
                    + Math.max(0, in.length() - pos) + " remain");
        }
        String result = in.substring(pos, pos + count);
        pos += count;
        return result;
    }

    public char nextClean() throws JSONException {
        while (pos < in.length()) {
            char c = in.charAt(pos++);
            switch (c) {
                case '\t':
                case '\n':
                case '\r':
                case ' ':
                    continue;
                case '#':
                    skipComment();
                    continue;
                case '/':
                    if (pos < in.length()) {
                        char peek = in.charAt(pos);
                        if (peek == '/') {
                            pos++;
                            skipComment();
                            continue;
                        } else if (peek == '*') {
                            pos++;
                            skipPast("*/");
                            continue;
                        }
                    }
                    return c;
                default:
                    return c;
            }
        }
        throw syntaxError("End of input at character " + pos);
    }

    private void skipComment() {
        while (pos < in.length() && in.charAt(pos) != '\n') {
            pos++;
        }
    }

    public Object nextValue() throws JSONException {
        char c = nextClean();
        switch (c) {
            case '"':
            case '\'':
                return nextString(c);
            case '{':
                back();
                return new JSONObject(this);
            case '[':
                back();
                return new JSONArray(this);
        }
        // Read a bare literal (number, true/false/null, or unquoted text). This is
        // lenient: it runs until a structural character or a control character.
        StringBuilder buf = new StringBuilder();
        while (c >= ' ' && ",:]};=".indexOf(c) < 0) {
            buf.append(c);
            c = next();
        }
        back();
        return JSONObject.stringToValue(buf.toString().trim());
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
                sb.append(in, start, pos - 1);
                return sb.toString();
            }
            if (c == '\\') {
                if (sb == null) {
                    sb = new StringBuilder();
                }
                sb.append(in, start, pos - 1);
                if (pos >= in.length()) {
                    throw syntaxError("Unterminated escape sequence at character " + pos);
                }
                c = in.charAt(pos++);
                switch (c) {
                    case 'u':
                        if (pos + 4 > in.length()) {
                            throw syntaxError("Unterminated escape sequence at character " + pos);
                        }
                        sb.append((char) ((dehexchar(in.charAt(pos++)) << 12)
                                + (dehexchar(in.charAt(pos++)) << 8)
                                + (dehexchar(in.charAt(pos++)) << 4)
                                + dehexchar(in.charAt(pos++))));
                        break;
                    case 't':
                        sb.append('\t');
                        break;
                    case 'b':
                        sb.append('\b');
                        break;
                    case 'n':
                        sb.append('\n');
                        break;
                    case 'f':
                        sb.append('\f');
                        break;
                    case 'r':
                        sb.append('\r');
                        break;
                    case '\r':
                        if (pos < in.length() && in.charAt(pos) == '\n') {
                            pos++;
                        }
                        break;
                    case '\n':
                        break;
                    default:
                        sb.append(c);
                        break;
                }
                start = pos;
            }
        }
        throw syntaxError("Unterminated string at character " + pos);
    }

    public String nextTo(String delimiters) {
        int start = pos;
        while (pos < in.length()) {
            char c = in.charAt(pos);
            if (c < ' ' || delimiters.indexOf(c) >= 0) {
                break;
            }
            pos++;
        }
        return in.substring(start, pos);
    }

    public String nextTo(char delimiter) {
        return nextTo(String.valueOf(delimiter));
    }

    public void skipPast(String to) {
        int index = in.indexOf(to, pos);
        if (index < 0) {
            pos = in.length();
        } else {
            pos = index + to.length();
        }
    }

    public void skipPast(char to) {
        while (pos < in.length() && in.charAt(pos) != to) {
            pos++;
        }
        if (pos < in.length()) {
            pos++;
        }
    }

    public void skipTo(String to) {
        int index = in.indexOf(to, pos);
        if (index >= 0) {
            pos = index;
        }
    }

    public void skipTo(char to) {
        while (pos < in.length() && in.charAt(pos) != to) {
            pos++;
        }
    }

    public JSONException syntaxError(String message) {
        return new JSONException(message + " at character " + pos);
    }

    @Override
    public String toString() {
        return in.substring(0, pos);
    }

    public static char dehexchar(char c) throws JSONException {
        if ('0' <= c && c <= '9') {
            return (char) (c - '0');
        } else if ('a' <= c && c <= 'f') {
            return (char) (c - 'a' + 10);
        } else if ('A' <= c && c <= 'F') {
            return (char) (c - 'A' + 10);
        }
        throw new JSONException("Invalid character '" + c + "' in hex escape");
    }
}
