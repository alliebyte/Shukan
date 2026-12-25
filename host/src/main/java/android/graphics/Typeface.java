// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.graphics.Typeface. A typeface is a family name ("sans-serif", "serif",
// "monospace" or a font name) or a font file, plus a style; the native backend (CoreText) picks
// the font. Android's Roboto is not on iOS, so "sans-serif" is the system font.
package android.graphics;

import java.io.File;

import shukan.host.natives.FontFile;

public class Typeface {
    public static final int NORMAL = 0;
    public static final int BOLD = 1;
    public static final int ITALIC = 2;
    public static final int BOLD_ITALIC = 3;

    public static final Typeface DEFAULT = new Typeface("sans-serif", null, NORMAL);
    public static final Typeface DEFAULT_BOLD = new Typeface("sans-serif", null, BOLD);
    public static final Typeface SANS_SERIF = new Typeface("sans-serif", null, NORMAL);
    public static final Typeface SERIF = new Typeface("serif", null, NORMAL);
    public static final Typeface MONOSPACE = new Typeface("monospace", null, NORMAL);

    final String family;
    final FontFile file;
    final int style;

    Typeface(String family, FontFile file, int style) {
        this.family = family;
        this.file = file;
        this.style = style;
    }

    public int getStyle() {
        return style;
    }

    public final boolean isBold() {
        return (style & BOLD) != 0;
    }

    public final boolean isItalic() {
        return (style & ITALIC) != 0;
    }

    public int getWeight() {
        return isBold() ? 700 : 400;
    }

    public static Typeface create(String familyName, int style) {
        return new Typeface(familyName == null ? "sans-serif" : familyName, null, style & BOLD_ITALIC);
    }

    public static Typeface create(Typeface family, int style) {
        if (family == null) {
            family = DEFAULT;
        }
        return new Typeface(family.family, family.file, style & BOLD_ITALIC);
    }

    public static Typeface create(Typeface family, int weight, boolean italic) {
        return create(family, (weight >= 600 ? BOLD : NORMAL) | (italic ? ITALIC : NORMAL));
    }

    public static Typeface defaultFromStyle(int style) {
        return create(DEFAULT, style);
    }

    /** A font file (TrueType or OpenType). Throws RuntimeException if it cannot be read, as Android does. */
    public static Typeface createFromFile(File file) {
        if (file == null || !file.isFile() || !file.canRead()) {
            throw new RuntimeException("Font not found " + file);
        }
        return new Typeface(null, new FontFile(file.getAbsolutePath()), NORMAL);
    }

    public static Typeface createFromFile(String path) {
        return createFromFile(new File(path));
    }

    @Override
    public boolean equals(Object o) {
        if (this == o) return true;
        if (!(o instanceof Typeface)) return false;
        Typeface t = (Typeface) o;
        return style == t.style && java.util.Objects.equals(family, t.family) && file == t.file;
    }

    @Override
    public int hashCode() {
        return java.util.Objects.hash(family, file, style);
    }
}
