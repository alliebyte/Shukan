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

    private static final byte SKIP = -1;
    private static final byte PADDING = -2;
    private static final byte[] VALUES = values('+', '/');
    private static final byte[] URL_VALUES = values('-', '_');

    private static byte[] values(char value62, char value63) {
        byte[] values = new byte[256];
        java.util.Arrays.fill(values, SKIP);
        for (int i = 0; i < 26; i++) {
            values['A' + i] = (byte) i;
            values['a' + i] = (byte) (26 + i);
        }
        for (int i = 0; i < 10; i++) {
            values['0' + i] = (byte) (52 + i);
        }
        values[value62] = 62;
        values[value63] = 63;
        values['='] = PADDING;
        return values;
    }

    private Base64() {
    }

    public static byte[] decode(String str, int flags) {
        return decode(str.getBytes(java.nio.charset.StandardCharsets.ISO_8859_1), flags);
    }

    public static byte[] decode(byte[] input, int flags) {
        return decode(input, 0, input.length, flags);
    }

    /**
     * Characters outside the chosen alphabet are skipped wherever they are, and padding may be missing.
     * Only a lone last character or misplaced padding is an error. java.util.Base64 has no such mode.
     */
    public static byte[] decode(byte[] input, int offset, int len, int flags) {
        byte[] values = (flags & URL_SAFE) != 0 ? URL_VALUES : VALUES;
        byte[] out = new byte[(int) (len * 3L / 4)];
        int size = 0;
        int bits = 0;
        // Characters of the current group of four, or once padding began: how many "=" are still due.
        int held = 0;
        int paddingDue = -1;
        for (int i = offset, end = offset + len; i < end; i++) {
            int value = values[input[i] & 0xff];
            if (value >= 0) {
                if (paddingDue >= 0) throw bad();
                bits = bits << 6 | value;
                if (++held == 4) {
                    out[size++] = (byte) (bits >> 16);
                    out[size++] = (byte) (bits >> 8);
                    out[size++] = (byte) bits;
                    held = 0;
                }
            } else if (value == PADDING) {
                if (paddingDue < 0) paddingDue = held == 0 ? 0 : 4 - held;
                if (paddingDue == 0 || held == 1) throw bad();
                paddingDue--;
            }
        }
        if (held == 1 || paddingDue > 0) throw bad();
        if (held == 2) {
            out[size++] = (byte) (bits >> 4);
        } else if (held == 3) {
            out[size++] = (byte) (bits >> 10);
            out[size++] = (byte) (bits >> 2);
        }
        return size == out.length ? out : java.util.Arrays.copyOf(out, size);
    }

    private static IllegalArgumentException bad() {
        return new IllegalArgumentException("bad base-64");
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
