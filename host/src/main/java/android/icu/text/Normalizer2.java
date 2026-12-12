// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.icu.text.Normalizer2 on java.text.Normalizer (the four standard forms).
package android.icu.text;

import java.text.Normalizer;

public final class Normalizer2 {
    private final Normalizer.Form form;
    private final boolean caseFold;

    private Normalizer2(Normalizer.Form form) {
        this(form, false);
    }

    private Normalizer2(Normalizer.Form form, boolean caseFold) {
        this.form = form;
        this.caseFold = caseFold;
    }

    /**
     * NFKC_Casefold: NFKC, full case folding, removal of default-ignorable code points (soft hyphen,
     * zero-width characters, variation selectors, ...), NFKC again. Java has no case folding table, so
     * the fold of a code point is its upper case lowered (which also gives the full folds such as
     * the German sharp s becoming "ss" and a final sigma becoming sigma), with the dotless i kept as ICU does.
     */
    public static Normalizer2 getNFKCCasefoldInstance() {
        return new Normalizer2(Normalizer.Form.NFKC, true);
    }

    public static Normalizer2 getNFCInstance() {
        return new Normalizer2(Normalizer.Form.NFC);
    }

    public static Normalizer2 getNFDInstance() {
        return new Normalizer2(Normalizer.Form.NFD);
    }

    public static Normalizer2 getNFKCInstance() {
        return new Normalizer2(Normalizer.Form.NFKC);
    }

    public static Normalizer2 getNFKDInstance() {
        return new Normalizer2(Normalizer.Form.NFKD);
    }

    public String normalize(CharSequence src) {
        String normalized = Normalizer.normalize(src, form);
        if (!caseFold) return normalized;
        StringBuilder folded = new StringBuilder(normalized.length());
        for (int i = 0; i < normalized.length(); ) {
            int c = normalized.codePointAt(i);
            i += Character.charCount(c);
            if (isDefaultIgnorable(c)) continue;
            folded.append(fold(c));
        }
        return Normalizer.normalize(folded, form);
    }

    private static String fold(int codePoint) {
        if (codePoint == 0x0131) return "\u0131";
        String text = new String(Character.toChars(codePoint));
        String result = text.toUpperCase(java.util.Locale.ROOT).toLowerCase(java.util.Locale.ROOT);
        // The capital sharp s lowers to the small one, which folds further.
        String again = result.toUpperCase(java.util.Locale.ROOT).toLowerCase(java.util.Locale.ROOT);
        return again;
    }

    /** The Default_Ignorable_Code_Point property (Unicode), which NFKC_Casefold removes. */
    static boolean isDefaultIgnorable(int c) {
        return c == 0x00AD || c == 0x034F || c == 0x061C || (c >= 0x115F && c <= 0x1160)
                || (c >= 0x17B4 && c <= 0x17B5) || (c >= 0x180B && c <= 0x180F)
                || (c >= 0x200B && c <= 0x200F) || (c >= 0x202A && c <= 0x202E)
                || (c >= 0x2060 && c <= 0x206F) || c == 0x3164 || (c >= 0xFE00 && c <= 0xFE0F)
                || c == 0xFEFF || c == 0xFFA0 || (c >= 0xFFF0 && c <= 0xFFF8)
                || (c >= 0x1BCA0 && c <= 0x1BCA3) || (c >= 0x1D173 && c <= 0x1D17A)
                || (c >= 0xE0000 && c <= 0xE0FFF);
    }

    public boolean isNormalized(CharSequence src) {
        if (!caseFold) return Normalizer.isNormalized(src, form);
        return normalize(src).contentEquals(src);
    }
}
