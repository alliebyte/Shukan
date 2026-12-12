// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.icu.text.BreakIterator on java.text.BreakIterator, which does the same job for
// the word, sentence and character cases extensions use.
package android.icu.text;

import java.text.CharacterIterator;
import java.util.Locale;

public class BreakIterator {
    public static final int DONE = java.text.BreakIterator.DONE;

    public static final int WORD_NONE = 0;
    public static final int WORD_NONE_LIMIT = 100;
    public static final int WORD_NUMBER = 100;
    public static final int WORD_NUMBER_LIMIT = 200;
    public static final int WORD_LETTER = 200;
    public static final int WORD_LETTER_LIMIT = 300;
    public static final int WORD_KANA = 300;
    public static final int WORD_KANA_LIMIT = 400;
    public static final int WORD_IDEO = 400;
    public static final int WORD_IDEO_LIMIT = 500;

    private final java.text.BreakIterator delegate;
    private String text = "";
    // Offsets the caller sees are the delegate's plus this: the begin index of a CharacterIterator
    // that does not start at 0.
    private int base = 0;

    private BreakIterator(java.text.BreakIterator delegate) {
        this.delegate = delegate;
    }

    public static BreakIterator getWordInstance() {
        return new BreakIterator(java.text.BreakIterator.getWordInstance());
    }

    public static BreakIterator getWordInstance(Locale where) {
        return new BreakIterator(java.text.BreakIterator.getWordInstance(where));
    }

    public static BreakIterator getSentenceInstance() {
        return new BreakIterator(java.text.BreakIterator.getSentenceInstance());
    }

    public static BreakIterator getSentenceInstance(Locale where) {
        return new BreakIterator(java.text.BreakIterator.getSentenceInstance(where));
    }

    public static BreakIterator getCharacterInstance() {
        return new BreakIterator(java.text.BreakIterator.getCharacterInstance());
    }

    public static BreakIterator getCharacterInstance(Locale where) {
        return new BreakIterator(java.text.BreakIterator.getCharacterInstance(where));
    }

    public static BreakIterator getLineInstance() {
        return new BreakIterator(java.text.BreakIterator.getLineInstance());
    }

    public static BreakIterator getLineInstance(Locale where) {
        return new BreakIterator(java.text.BreakIterator.getLineInstance(where));
    }

    public void setText(String text) {
        this.text = text;
        this.base = 0;
        delegate.setText(text);
    }

    /** Breaks the text between the iterator's begin and end index; offsets are in the iterator's own numbering. */
    public void setText(CharacterIterator iterator) {
        int index = iterator.getIndex();
        int begin = iterator.getBeginIndex();
        StringBuilder all = new StringBuilder();
        for (char c = iterator.first(); c != CharacterIterator.DONE; c = iterator.next()) {
            all.append(c);
        }
        iterator.setIndex(index);
        this.text = all.toString();
        this.base = begin;
        delegate.setText(this.text);
    }

    public int first() {
        return out(delegate.first());
    }

    public int last() {
        return out(delegate.last());
    }

    /**
     * ICU's word rule status of the segment that ends at the current boundary: 0 for spaces and
     * punctuation, 100 for numbers, 200 for letters, 300 for kana, 400 for ideographs. java.text has no
     * rule status, so it is worked out from that segment's text.
     */
    public int getRuleStatus() {
        int end = delegate.current();
        if (end <= 0) return WORD_NONE;
        int start = delegate.preceding(end);
        if (start == DONE) return WORD_NONE;
        delegate.following(start); // back to where we were
        int status = WORD_NONE;
        for (int i = start; i < end; ) {
            int c = text.codePointAt(i);
            i += Character.charCount(c);
            Character.UnicodeScript script = Character.UnicodeScript.of(c);
            if (script == Character.UnicodeScript.HIRAGANA || script == Character.UnicodeScript.KATAKANA) {
                return WORD_KANA;
            } else if (script == Character.UnicodeScript.HAN) {
                return WORD_IDEO;
            } else if (Character.isLetter(c)) {
                status = WORD_LETTER;
            } else if (Character.isDigit(c) && status == WORD_NONE) {
                status = WORD_NUMBER;
            }
        }
        return status;
    }

    public int next() {
        return out(delegate.next());
    }

    public int next(int n) {
        return out(delegate.next(n));
    }

    public int previous() {
        return out(delegate.previous());
    }

    public int current() {
        return out(delegate.current());
    }

    public int following(int offset) {
        return out(delegate.following(in(offset)));
    }

    public int preceding(int offset) {
        return out(delegate.preceding(in(offset)));
    }

    public boolean isBoundary(int offset) {
        return delegate.isBoundary(in(offset));
    }

    private int out(int offset) {
        return offset == DONE ? DONE : offset + base;
    }

    private int in(int offset) {
        return offset - base;
    }
}
