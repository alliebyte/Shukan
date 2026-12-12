// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.SpannedString, plain text with no spans.
package android.text;

import java.lang.reflect.Array;

public final class SpannedString implements Spanned {
    private final String text;

    public SpannedString(CharSequence source) {
        this.text = source.toString();
    }

    public static SpannedString valueOf(CharSequence source) {
        return source instanceof SpannedString ? (SpannedString) source : new SpannedString(source);
    }

    @Override
    @SuppressWarnings("unchecked")
    public <T> T[] getSpans(int start, int end, Class<T> type) {
        return (T[]) Array.newInstance(type == null ? Object.class : type, 0);
    }

    @Override
    public int getSpanStart(Object tag) {
        return -1;
    }

    @Override
    public int getSpanEnd(Object tag) {
        return -1;
    }

    @Override
    public int getSpanFlags(Object tag) {
        return 0;
    }

    @Override
    public int nextSpanTransition(int start, int limit, Class type) {
        return limit;
    }

    @Override
    public int length() {
        return text.length();
    }

    @Override
    public char charAt(int index) {
        return text.charAt(index);
    }

    @Override
    public CharSequence subSequence(int start, int end) {
        return new SpannedString(text.substring(start, end));
    }

    @Override
    public String toString() {
        return text;
    }

    @Override
    public boolean equals(Object o) {
        return o instanceof SpannedString && ((SpannedString) o).text.equals(text);
    }

    @Override
    public int hashCode() {
        return text.hashCode();
    }
}
