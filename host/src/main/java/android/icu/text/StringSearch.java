// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.icu.text.StringSearch, a search for a pattern in a text that compares with a
// collator (so it can ignore case and accents). java has no equivalent. This one turns the pattern
// and the text into the collator's comparison keys (RuleBasedCollator.elementKeys, one list per
// "character cluster": a character with the combining marks after it) and looks for the pattern's
// keys in the text's keys with a linear (Knuth-Morris-Pratt) search. A match must start at the first key
// of a cluster and end at the last key of one, so "cafe" does not match inside an "e" that
// carries an accent the collator's strength notices.
package android.icu.text;

import java.text.CharacterIterator;
import java.text.StringCharacterIterator;
import java.util.Arrays;
import java.util.Locale;

public class StringSearch {
    public static final int DONE = -1;

    private String pattern;
    private String target = "";
    private int base = 0; // begin index of the target's CharacterIterator
    private RuleBasedCollator collator;
    private boolean overlapping = false;
    private int position = 0;
    private int matchStart = DONE;
    private int matchLength = 0;

    // Built when a search starts; see prepare().
    private long[] patternKeys;
    private long[] targetKeys;
    private int[] keyCluster;    // cluster number of each target key
    private int[] clusterStart;  // start offset of each cluster, plus the text length at the end

    public StringSearch(String pattern, CharacterIterator target, RuleBasedCollator collator) {
        this.pattern = pattern;
        this.collator = collator;
        setTarget(target);
    }

    public StringSearch(String pattern, CharacterIterator target, Locale locale) {
        this(pattern, target, (RuleBasedCollator) Collator.getInstance(locale));
    }

    public StringSearch(String pattern, String target) {
        this(pattern, new StringCharacterIterator(target), (RuleBasedCollator) Collator.getInstance());
    }

    public void setPattern(String pattern) {
        this.pattern = pattern;
        reset();
    }

    public String getPattern() {
        return pattern;
    }

    public void setTarget(CharacterIterator iterator) {
        StringBuilder all = new StringBuilder();
        int index = iterator.getIndex();
        base = iterator.getBeginIndex();
        for (char c = iterator.first(); c != CharacterIterator.DONE; c = iterator.next()) {
            all.append(c);
        }
        iterator.setIndex(index);
        target = all.toString();
        reset();
    }

    public CharacterIterator getTarget() {
        return new StringCharacterIterator(target, base, base + target.length(), base);
    }

    public void setCollator(RuleBasedCollator collator) {
        this.collator = collator;
        reset();
    }

    public RuleBasedCollator getCollator() {
        return collator;
    }

    public void setOverlapping(boolean allowed) {
        overlapping = allowed;
    }

    public boolean isOverlapping() {
        return overlapping;
    }

    public void reset() {
        position = 0;
        matchStart = DONE;
        matchLength = 0;
        patternKeys = null;
        targetKeys = null;
    }

    public void setIndex(int index) {
        int offset = index - base;
        if (offset < 0 || offset > target.length()) throw new IndexOutOfBoundsException("index " + index);
        position = offset;
        matchStart = DONE;
        matchLength = 0;
    }

    public int getIndex() {
        return (matchStart == DONE ? position : matchStart) + base;
    }

    public int first() {
        reset();
        return search();
    }

    public int following(int offset) {
        setIndex(offset);
        return search();
    }

    public int next() {
        if (matchStart != DONE) {
            position = overlapping ? matchStart + 1 : matchStart + Math.max(matchLength, 1);
        }
        return search();
    }

    public int getMatchStart() {
        return matchStart == DONE ? DONE : matchStart + base;
    }

    public int getMatchLength() {
        return matchLength;
    }

    public String getMatchedText() {
        return matchStart == DONE ? null : target.substring(matchStart, matchStart + matchLength);
    }

    private int search() {
        matchStart = DONE;
        matchLength = 0;
        if (pattern == null || pattern.isEmpty()) return DONE;
        prepare();
        int m = patternKeys.length;
        int n = targetKeys.length;
        if (m == 0) return DONE;

        int[] failure = failureTable(patternKeys);
        int k = 0;
        for (int i = firstKeyAtOrAfter(position); i < n; i++) {
            while (k > 0 && targetKeys[i] != patternKeys[k]) k = failure[k - 1];
            if (targetKeys[i] == patternKeys[k]) k++;
            if (k == m) {
                int first = i - m + 1;
                if (first >= 0 && startsCluster(first) && endsCluster(i)) {
                    int start = clusterStart[keyCluster[first]];
                    // A match goes up to the end of the cluster: marks that carry nothing at this strength belong to it.
                    int end = clusterStart[keyCluster[i] + 1];
                    // Keys before the search position can belong to this match only if it starts at or after it.
                    if (start >= position) {
                        matchStart = start;
                        matchLength = end - start;
                        position = start;
                        return start + base;
                    }
                }
                k = failure[k - 1];
            }
        }
        position = target.length();
        return DONE;
    }

    /** Computes the comparison keys of the pattern and the target, once per search. */
    private void prepare() {
        if (patternKeys != null && targetKeys != null) return;
        patternKeys = collator.elementKeys(pattern);

        int[] starts = new int[target.length() + 1];
        int[] clusterOfKey = new int[target.length() + 1];
        long[] keys = new long[target.length() + 1];
        int clusters = 0;
        int count = 0;
        for (int i = 0; i < target.length(); ) {
            int end = i + Character.charCount(target.codePointAt(i));
            while (end < target.length() && isMark(target.codePointAt(end))) {
                end += Character.charCount(target.codePointAt(end));
            }
            starts[clusters] = i;
            long[] clusterKeys = collator.elementKeys(target.substring(i, end));
            if (count + clusterKeys.length > keys.length) {
                keys = Arrays.copyOf(keys, Math.max(keys.length * 2, count + clusterKeys.length));
                clusterOfKey = Arrays.copyOf(clusterOfKey, keys.length);
            }
            for (long key : clusterKeys) {
                keys[count] = key;
                clusterOfKey[count++] = clusters;
            }
            clusters++;
            i = end;
        }
        starts[clusters] = target.length();
        targetKeys = Arrays.copyOf(keys, count);
        keyCluster = Arrays.copyOf(clusterOfKey, count);
        clusterStart = Arrays.copyOf(starts, clusters + 1);
    }

    private boolean startsCluster(int key) {
        return key == 0 || keyCluster[key - 1] != keyCluster[key];
    }

    private boolean endsCluster(int key) {
        return key == targetKeys.length - 1 || keyCluster[key + 1] != keyCluster[key];
    }

    /** Index of the first key whose cluster starts at or after the text offset (binary search). */
    private int firstKeyAtOrAfter(int offset) {
        int low = 0;
        int high = targetKeys.length;
        while (low < high) {
            int middle = (low + high) >>> 1;
            if (clusterStart[keyCluster[middle]] < offset) low = middle + 1; else high = middle;
        }
        return low;
    }

    private static int[] failureTable(long[] keys) {
        int[] failure = new int[keys.length];
        for (int i = 1, k = 0; i < keys.length; i++) {
            while (k > 0 && keys[i] != keys[k]) k = failure[k - 1];
            if (keys[i] == keys[k]) k++;
            failure[i] = k;
        }
        return failure;
    }

    private static boolean isMark(int codePoint) {
        int type = Character.getType(codePoint);
        return type == Character.NON_SPACING_MARK || type == Character.COMBINING_SPACING_MARK
                || type == Character.ENCLOSING_MARK;
    }
}
