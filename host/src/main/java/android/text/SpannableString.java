// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.SpannableString, text with spans that can be set and removed. The host's
// layout and drawing use only the text (see StaticLayout); the spans are kept for code that reads
// them back. getSpans returns spans in the order they were set, ignoring SPAN_PRIORITY.
package android.text;

import java.lang.reflect.Array;
import java.util.ArrayList;

public class SpannableString implements Spannable {
    private static final class Entry {
        final Object what;
        int start;
        int end;
        int flags;

        Entry(Object what, int start, int end, int flags) {
            this.what = what;
            this.start = start;
            this.end = end;
            this.flags = flags;
        }
    }

    private final String text;
    private final ArrayList<Entry> spans = new ArrayList<>();

    public SpannableString(CharSequence source) {
        this(source, 0, source.length());
    }

    private SpannableString(CharSequence source, int start, int end) {
        text = source.toString().substring(start, end);
        if (source instanceof Spanned) {
            Spanned spanned = (Spanned) source;
            for (Object what : spanned.getSpans(start, end, Object.class)) {
                int s = Math.max(spanned.getSpanStart(what), start) - start;
                int e = Math.min(spanned.getSpanEnd(what), end) - start;
                if (s <= e) {
                    spans.add(new Entry(what, s, e, spanned.getSpanFlags(what)));
                }
            }
        }
    }

    public static SpannableString valueOf(CharSequence source) {
        return source instanceof SpannableString ? (SpannableString) source : new SpannableString(source);
    }

    @Override
    public void setSpan(Object what, int start, int end, int flags) {
        if (start < 0 || end < start || end > text.length()) {
            throw new IndexOutOfBoundsException("setSpan (" + start + " ... " + end + ") ends beyond length " + text.length());
        }
        Entry entry = find(what);
        if (entry == null) {
            spans.add(new Entry(what, start, end, flags));
        } else {
            entry.start = start;
            entry.end = end;
            entry.flags = flags;
        }
    }

    @Override
    public void removeSpan(Object what) {
        Entry entry = find(what);
        if (entry != null) {
            spans.remove(entry);
        }
    }

    private Entry find(Object what) {
        for (Entry entry : spans) {
            if (entry.what == what) return entry;
        }
        return null;
    }

    /** As on Android: spans touching [start, end), except non-empty spans that only meet a non-empty range at its edge. */
    @Override
    @SuppressWarnings("unchecked")
    public <T> T[] getSpans(int start, int end, Class<T> type) {
        Class<?> kind = type == null ? Object.class : type;
        ArrayList<Object> found = new ArrayList<>();
        for (Entry entry : spans) {
            if (!kind.isInstance(entry.what) || entry.start > end || entry.end < start) continue;
            if (entry.start != entry.end && start != end && (entry.start == end || entry.end == start)) continue;
            found.add(entry.what);
        }
        return found.toArray((T[]) Array.newInstance(kind, found.size()));
    }

    @Override
    public int getSpanStart(Object tag) {
        Entry entry = find(tag);
        return entry == null ? -1 : entry.start;
    }

    @Override
    public int getSpanEnd(Object tag) {
        Entry entry = find(tag);
        return entry == null ? -1 : entry.end;
    }

    @Override
    public int getSpanFlags(Object tag) {
        Entry entry = find(tag);
        return entry == null ? 0 : entry.flags;
    }

    @Override
    public int nextSpanTransition(int start, int limit, Class type) {
        Class<?> kind = type == null ? Object.class : type;
        for (Entry entry : spans) {
            if (!kind.isInstance(entry.what)) continue;
            if (entry.start > start && entry.start < limit) limit = entry.start;
            if (entry.end > start && entry.end < limit) limit = entry.end;
        }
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
        if (start < 0 || end < start || end > text.length()) {
            throw new IndexOutOfBoundsException("subSequence (" + start + " ... " + end + ") of length " + text.length());
        }
        return new SpannableString(this, start, end);
    }

    @Override
    public String toString() {
        return text;
    }
}
