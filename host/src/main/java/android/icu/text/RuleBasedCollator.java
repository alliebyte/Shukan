// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.icu.text.RuleBasedCollator on java.text.RuleBasedCollator. The strengths map one
// to one (primary ignores case and accents, secondary notices accents, tertiary notices case). Two
// differences from java.text are bridged by rewriting the text before it is compared:
//  - java.text ignores spaces and hyphens, ICU does not: they are replaced by two rarely used
//    characters that java.text does give a weight (so "a bc" and "ab c" differ);
//  - ICU ignores default-ignorable characters (soft hyphen, zero-width space, ...) completely;
//    java.text gives them a weight at secondary strength and above: they are removed.
// The ICU "case level" option, which makes a primary or secondary comparison notice case as well, is
// done as an extra comparison of the case pattern, and in searches by keeping the tertiary weight.
package android.icu.text;

import java.text.CollationElementIterator;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.List;

public class RuleBasedCollator extends Collator {
    private static final char SPACE_STAND_IN = '¸';
    private static final char DASH_STAND_IN = '¯';

    private final java.text.RuleBasedCollator delegate;
    private int strength = TERTIARY;
    private boolean caseLevel = false;

    RuleBasedCollator(java.text.Collator delegate) {
        this.delegate = (java.text.RuleBasedCollator) delegate;
        // ICU's default strength is tertiary.
        delegate.setStrength(java.text.Collator.TERTIARY);
    }

    @Override
    public void setStrength(int newStrength) {
        switch (newStrength) {
            case PRIMARY:
                delegate.setStrength(java.text.Collator.PRIMARY);
                break;
            case SECONDARY:
                delegate.setStrength(java.text.Collator.SECONDARY);
                break;
            case TERTIARY:
                delegate.setStrength(java.text.Collator.TERTIARY);
                break;
            case QUATERNARY:
            case IDENTICAL:
                delegate.setStrength(java.text.Collator.IDENTICAL);
                break;
            default:
                throw new IllegalArgumentException("Invalid strength " + newStrength);
        }
        strength = newStrength;
    }

    @Override
    public int getStrength() {
        return strength;
    }

    @Override
    public void setDecomposition(int decomposition) {
        switch (decomposition) {
            case NO_DECOMPOSITION:
                delegate.setDecomposition(java.text.Collator.NO_DECOMPOSITION);
                break;
            case CANONICAL_DECOMPOSITION:
                delegate.setDecomposition(java.text.Collator.CANONICAL_DECOMPOSITION);
                break;
            default:
                throw new IllegalArgumentException("Invalid decomposition " + decomposition);
        }
    }

    @Override
    public int getDecomposition() {
        return delegate.getDecomposition() == java.text.Collator.NO_DECOMPOSITION
                ? NO_DECOMPOSITION : CANONICAL_DECOMPOSITION;
    }

    public void setCaseLevel(boolean value) {
        caseLevel = value;
    }

    public boolean isCaseLevel() {
        return caseLevel;
    }

    @Override
    public int compare(String source, String target) {
        int result = delegate.compare(prepare(source), prepare(target));
        if (result != 0 || !caseLevel || strength >= TERTIARY) return result;
        return Integer.signum(casePattern(source).compareTo(casePattern(target)));
    }

    /** The text as java.text should see it, see the class comment. */
    String prepare(String text) {
        StringBuilder out = null;
        for (int i = 0; i < text.length(); ) {
            int c = text.codePointAt(i);
            int width = Character.charCount(c);
            int replacement = c;
            if (Normalizer2.isDefaultIgnorable(c)) {
                replacement = -1;
            } else if (Character.isWhitespace(c) || Character.isSpaceChar(c)) {
                replacement = SPACE_STAND_IN;
            } else if (Character.getType(c) == Character.DASH_PUNCTUATION) {
                replacement = DASH_STAND_IN;
            }
            if (replacement != c && out == null) {
                out = new StringBuilder(text.length()).append(text, 0, i);
            }
            if (out != null && replacement >= 0) out.appendCodePoint(replacement);
            i += width;
        }
        return out == null ? text : out.toString();
    }

    /**
     * The collation elements of the text reduced to what this collator's strength compares, as one
     * number each, in order. Elements that carry nothing at this strength are left out.
     */
    long[] elementKeys(String text) {
        CollationElementIterator elements = delegate.getCollationElementIterator(prepare(text));
        List<Long> keys = new ArrayList<>();
        for (int e = elements.next(); e != CollationElementIterator.NULLORDER; e = elements.next()) {
            long primary = CollationElementIterator.primaryOrder(e) & 0xFFFFL;
            long secondary = CollationElementIterator.secondaryOrder(e) & 0xFFL;
            long tertiary = CollationElementIterator.tertiaryOrder(e) & 0xFFL;
            long key = primary << 16;
            if (strength >= SECONDARY) key |= secondary << 8;
            if (strength >= TERTIARY || caseLevel) key |= tertiary;
            if (key != 0) keys.add(key);
        }
        long[] result = new long[keys.size()];
        for (int i = 0; i < result.length; i++) result[i] = keys.get(i);
        return result;
    }

    /** One character per base letter: lower case sorts before upper case, as in ICU. */
    private static String casePattern(String text) {
        String base = Normalizer.normalize(text, Normalizer.Form.NFD);
        StringBuilder pattern = new StringBuilder();
        for (int i = 0; i < base.length(); ) {
            int c = base.codePointAt(i);
            i += Character.charCount(c);
            if (Character.getType(c) == Character.NON_SPACING_MARK) continue;
            if (Character.isUpperCase(c) || Character.isTitleCase(c)) {
                pattern.append('1');
            } else if (Character.isLowerCase(c)) {
                pattern.append('0');
            }
        }
        return pattern.toString();
    }
}
