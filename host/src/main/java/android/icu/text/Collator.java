// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.icu.text.Collator. Android's ICU hands out a RuleBasedCollator; here it is
// backed by java.text.Collator, which has the same strengths and decomposition modes.
package android.icu.text;

import java.util.Comparator;
import java.util.Locale;

public abstract class Collator implements Comparator<Object> {
    public static final int PRIMARY = 0;
    public static final int SECONDARY = 1;
    public static final int TERTIARY = 2;
    public static final int QUATERNARY = 3;
    public static final int IDENTICAL = 15;
    public static final int NO_DECOMPOSITION = 16;
    public static final int CANONICAL_DECOMPOSITION = 17;

    public static Collator getInstance() {
        return getInstance(Locale.getDefault());
    }

    public static Collator getInstance(Locale where) {
        return new RuleBasedCollator(java.text.Collator.getInstance(where));
    }

    public abstract void setStrength(int strength);

    public abstract int getStrength();

    public abstract void setDecomposition(int decomposition);

    public abstract int getDecomposition();

    public abstract int compare(String source, String target);

    @Override
    public int compare(Object source, Object target) {
        return compare((String) source, (String) target);
    }

    public boolean equals(String source, String target) {
        return compare(source, target) == 0;
    }
}
