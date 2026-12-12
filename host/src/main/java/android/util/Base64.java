// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.util.Base64 on java.util.Base64, with Android's flags and its line-wrapping rules
// (DEFAULT wraps at 76 characters with "\n", CRLF with "\r\n", NO_WRAP does not wrap).
package android.util;

public final class Base64 {
    public static final int DEFAULT = 0;
    public static final int NO_PADDING = 1;
    public static final int NO_WRAP = 2;
    public static final int CRLF = 4;
    public static final int URL_SAFE = 8;
    public static final int NO_CLOSE = 16;

    private Base64() {
    }

    public static byte[] decode(String str, int flags) {
        return decode(str.getBytes(java.nio.charset.StandardCharsets.ISO_8859_1), flags);
    }

    public static byte[] decode(byte[] input, int flags) {
        return decode(input, 0, input.length, flags);
    }

    public static byte[] decode(byte[] input, int offset, int len, int flags) {
        // Android ignores whitespace anywhere in the input.
        StringBuilder clean = new StringBuilder(len);
        for (int i = offset; i < offset + len; i++) {
            char c = (char) (input[i] & 0xff);
            if (c != ' ' && c != '\n' && c != '\r' && c != '\t') {
                clean.append(c);
            }
        }
        byte[] bytes = clean.toString().getBytes(java.nio.charset.StandardCharsets.ISO_8859_1);
        java.util.Base64.Decoder decoder = (flags & URL_SAFE) != 0
                ? java.util.Base64.getUrlDecoder()
                : java.util.Base64.getDecoder();
        try {
            return decoder.decode(bytes);
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("bad base-64", e);
        }
    }

    public static byte[] encode(byte[] input, int flags) {
        return encode(input, 0, input.length, flags);
    }

    public static byte[] encode(byte[] input, int offset, int len, int flags) {
        java.util.Base64.Encoder encoder = (flags & URL_SAFE) != 0
                ? java.util.Base64.getUrlEncoder()
                : java.util.Base64.getEncoder();
        if ((flags & NO_PADDING) != 0) {
            encoder = encoder.withoutPadding();
        }
        byte[] plain = encoder.encode(java.util.Arrays.copyOfRange(input, offset, offset + len));
        if ((flags & NO_WRAP) != 0) {
            return plain;
        }
        // Android's DEFAULT ends every 76-character line, including the last, with a newline.
        String newline = (flags & CRLF) != 0 ? "\r\n" : "\n";
        StringBuilder out = new StringBuilder(plain.length + plain.length / 76 * 2 + 2);
        for (int i = 0; i < plain.length; i += 76) {
            out.append(new String(plain, i, Math.min(76, plain.length - i), java.nio.charset.StandardCharsets.ISO_8859_1));
            out.append(newline);
        }
        return out.toString().getBytes(java.nio.charset.StandardCharsets.ISO_8859_1);
    }

    public static String encodeToString(byte[] input, int flags) {
        return new String(encode(input, flags), java.nio.charset.StandardCharsets.ISO_8859_1);
    }

    public static String encodeToString(byte[] input, int offset, int len, int flags) {
        return new String(encode(input, offset, len, flags), java.nio.charset.StandardCharsets.ISO_8859_1);
    }
}
