// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.graphics.Paint: colour, alpha, filtering and the text settings. Text is measured
// and drawn by the native backend (CoreText); fonts differ from Android's, so text widths differ a
// little, as they do between Android devices.
package android.graphics;

import shukan.host.natives.Natives;

public class Paint {
    public static final int ANTI_ALIAS_FLAG = 0x01;
    public static final int FILTER_BITMAP_FLAG = 0x02;
    public static final int DITHER_FLAG = 0x04;
    public static final int UNDERLINE_TEXT_FLAG = 0x08;
    public static final int STRIKE_THRU_TEXT_FLAG = 0x10;
    public static final int FAKE_BOLD_TEXT_FLAG = 0x20;
    public static final int LINEAR_TEXT_FLAG = 0x40;
    public static final int SUBPIXEL_TEXT_FLAG = 0x80;
    public static final int EMBEDDED_BITMAP_TEXT_FLAG = 0x400;
    /** Set on every new or reset paint, whatever flags were passed, as on Android 10 and later. */
    private static final int HIDDEN_DEFAULT_PAINT_FLAGS = 0x100 /* DEV_KERN_TEXT_FLAG */ | EMBEDDED_BITMAP_TEXT_FLAG | FILTER_BITMAP_FLAG;

    public enum Style {
        FILL(0),
        STROKE(1),
        FILL_AND_STROKE(2);

        final int nativeInt;

        Style(int nativeInt) {
            this.nativeInt = nativeInt;
        }
    }

    public enum Cap {
        BUTT(0),
        ROUND(1),
        SQUARE(2);

        final int nativeInt;

        Cap(int nativeInt) {
            this.nativeInt = nativeInt;
        }
    }

    public enum Join {
        MITER(0),
        ROUND(1),
        BEVEL(2);

        final int nativeInt;

        Join(int nativeInt) {
            this.nativeInt = nativeInt;
        }
    }

    public enum Align {
        LEFT(0),
        CENTER(1),
        RIGHT(2);

        final int nativeInt;

        Align(int nativeInt) {
            this.nativeInt = nativeInt;
        }
    }

    public static class FontMetrics {
        public float top;
        public float ascent;
        public float descent;
        public float bottom;
        public float leading;
    }

    public static class FontMetricsInt {
        public int top;
        public int ascent;
        public int descent;
        public int bottom;
        public int leading;
    }

    private int flags;
    private int color = 0xFF000000;
    private Style style = Style.FILL;
    private Cap strokeCap = Cap.BUTT;
    private Join strokeJoin = Join.MITER;
    private float strokeWidth;
    private float strokeMiter = 4.0f;
    private float textSize = 12.0f;
    private float textScaleX = 1.0f;
    private float textSkewX;
    private float letterSpacing;
    private Typeface typeface;
    private Align textAlign = Align.LEFT;

    public Paint() {
        this(ANTI_ALIAS_FLAG);
    }

    public Paint(int flags) {
        this.flags = flags | HIDDEN_DEFAULT_PAINT_FLAGS;
    }

    public Paint(Paint paint) {
        set(paint);
    }

    public void set(Paint src) {
        if (src == this) return;
        flags = src.flags;
        color = src.color;
        style = src.style;
        strokeCap = src.strokeCap;
        strokeJoin = src.strokeJoin;
        strokeWidth = src.strokeWidth;
        strokeMiter = src.strokeMiter;
        textSize = src.textSize;
        textScaleX = src.textScaleX;
        textSkewX = src.textSkewX;
        letterSpacing = src.letterSpacing;
        typeface = src.typeface;
        textAlign = src.textAlign;
    }

    public void reset() {
        set(new Paint());
    }

    public int getFlags() {
        return flags;
    }

    public void setFlags(int flags) {
        this.flags = flags;
    }

    private void setFlag(int flag, boolean on) {
        flags = on ? (flags | flag) : (flags & ~flag);
    }

    public final boolean isAntiAlias() {
        return (flags & ANTI_ALIAS_FLAG) != 0;
    }

    public void setAntiAlias(boolean aa) {
        setFlag(ANTI_ALIAS_FLAG, aa);
    }

    public final boolean isFilterBitmap() {
        return (flags & FILTER_BITMAP_FLAG) != 0;
    }

    public void setFilterBitmap(boolean filter) {
        setFlag(FILTER_BITMAP_FLAG, filter);
    }

    public final boolean isDither() {
        return (flags & DITHER_FLAG) != 0;
    }

    public void setDither(boolean dither) {
        setFlag(DITHER_FLAG, dither);
    }

    public final boolean isFakeBoldText() {
        return (flags & FAKE_BOLD_TEXT_FLAG) != 0;
    }

    public void setFakeBoldText(boolean fakeBoldText) {
        setFlag(FAKE_BOLD_TEXT_FLAG, fakeBoldText);
    }

    public final boolean isUnderlineText() {
        return (flags & UNDERLINE_TEXT_FLAG) != 0;
    }

    public void setUnderlineText(boolean underlineText) {
        setFlag(UNDERLINE_TEXT_FLAG, underlineText);
    }

    public final boolean isStrikeThruText() {
        return (flags & STRIKE_THRU_TEXT_FLAG) != 0;
    }

    public void setStrikeThruText(boolean strikeThruText) {
        setFlag(STRIKE_THRU_TEXT_FLAG, strikeThruText);
    }

    public void setSubpixelText(boolean subpixelText) {
        setFlag(SUBPIXEL_TEXT_FLAG, subpixelText);
    }

    public void setLinearText(boolean linearText) {
        setFlag(LINEAR_TEXT_FLAG, linearText);
    }

    public int getColor() {
        return color;
    }

    public void setColor(int color) {
        this.color = color;
    }

    public int getAlpha() {
        return color >>> 24;
    }

    public void setAlpha(int a) {
        color = ((a & 0xFF) << 24) | (color & 0x00FFFFFF);
    }

    public void setARGB(int a, int r, int g, int b) {
        setColor((a << 24) | (r << 16) | (g << 8) | b);
    }

    public Style getStyle() {
        return style;
    }

    public void setStyle(Style style) {
        this.style = style;
    }

    public Cap getStrokeCap() {
        return strokeCap;
    }

    public void setStrokeCap(Cap cap) {
        this.strokeCap = cap;
    }

    public Join getStrokeJoin() {
        return strokeJoin;
    }

    public void setStrokeJoin(Join join) {
        this.strokeJoin = join;
    }

    public float getStrokeWidth() {
        return strokeWidth;
    }

    public void setStrokeWidth(float width) {
        this.strokeWidth = width;
    }

    public float getStrokeMiter() {
        return strokeMiter;
    }

    public void setStrokeMiter(float miter) {
        this.strokeMiter = miter;
    }

    public float getTextSize() {
        return textSize;
    }

    public void setTextSize(float textSize) {
        if (textSize > 0) {
            this.textSize = textSize;
        }
    }

    public float getTextScaleX() {
        return textScaleX;
    }

    public void setTextScaleX(float scaleX) {
        this.textScaleX = scaleX;
    }

    public float getTextSkewX() {
        return textSkewX;
    }

    public void setTextSkewX(float skewX) {
        this.textSkewX = skewX;
    }

    public float getLetterSpacing() {
        return letterSpacing;
    }

    public void setLetterSpacing(float letterSpacing) {
        this.letterSpacing = letterSpacing;
    }

    public Typeface getTypeface() {
        return typeface;
    }

    public Typeface setTypeface(Typeface typeface) {
        this.typeface = typeface;
        return typeface;
    }

    public Align getTextAlign() {
        return textAlign;
    }

    public void setTextAlign(Align align) {
        this.textAlign = align;
    }

    // ---- Text (native backend) ----

    Typeface font() {
        Typeface t = typeface == null ? Typeface.DEFAULT : typeface;
        if (isFakeBoldText() && !t.isBold()) {
            t = Typeface.create(t, t.style | Typeface.BOLD);
        }
        return t;
    }

    /** What Natives.textMeasure writes (width, ascent, descent, ...) for text at this paint's size and font. */
    float[] measure(String text) {
        Typeface t = font();
        float[] out = new float[10];
        Natives.textMeasure(text, t.family, t.file, t.style, textSize, textScaleX, textSkewX, letterSpacing, out);
        return out;
    }

    /**
     * Not Android API: for the host's android.text.StaticLayout. The end offset of each line when text
     * is wrapped at width (CoreText's line breaking, which follows the Unicode rules as Android's does).
     */
    public int[] shukanLineBreaks(String text, float width) {
        Typeface t = font();
        return Natives.textBreak(text, t.family, t.file, t.style, textSize, textScaleX, textSkewX, letterSpacing,
            Math.max(width, 0));
    }

    /**
     * Whether the paint's typeface, or a font the system falls back to for it, has a glyph for each
     * character of string (as on Android, where the typeface's font collection includes the system's
     * fallback fonts). Meant for one code point at a time; unlike Android, a longer string counts if
     * each of its characters has a glyph, not only if one glyph draws the whole sequence.
     */
    public boolean hasGlyph(String string) {
        if (string == null) throw new IllegalArgumentException("string cannot be null");
        Typeface t = font();
        return Natives.textHasGlyph(string, t.family, t.file, t.style);
    }

    public float measureText(String text) {
        if (text == null) throw new IllegalArgumentException("text cannot be null");
        if (text.isEmpty()) return 0;
        return measure(text)[0];
    }

    public float measureText(String text, int start, int end) {
        return measureText(text.substring(start, end));
    }

    public float measureText(CharSequence text, int start, int end) {
        return measureText(text.subSequence(start, end).toString());
    }

    public float measureText(char[] text, int index, int count) {
        return measureText(new String(text, index, count));
    }

    public float getFontMetrics(FontMetrics metrics) {
        float[] m = measure("");
        if (metrics != null) {
            metrics.ascent = m[1];
            metrics.descent = m[2];
            metrics.leading = m[3];
            metrics.top = m[4];
            metrics.bottom = m[5];
        }
        return m[2] - m[1] + m[3];
    }

    public FontMetrics getFontMetrics() {
        FontMetrics metrics = new FontMetrics();
        getFontMetrics(metrics);
        return metrics;
    }

    public int getFontMetricsInt(FontMetricsInt metrics) {
        float[] m = measure("");
        if (metrics != null) {
            metrics.ascent = (int) Math.floor(m[1]);
            metrics.descent = (int) Math.ceil(m[2]);
            metrics.leading = (int) Math.ceil(m[3]);
            metrics.top = (int) Math.floor(m[4]);
            metrics.bottom = (int) Math.ceil(m[5]);
        }
        return (int) Math.ceil(m[2] - m[1] + m[3]);
    }

    public FontMetricsInt getFontMetricsInt() {
        FontMetricsInt metrics = new FontMetricsInt();
        getFontMetricsInt(metrics);
        return metrics;
    }

    public float getFontSpacing() {
        return getFontMetrics(null);
    }

    public float ascent() {
        return measure("")[1];
    }

    public float descent() {
        return measure("")[2];
    }

    /** The smallest whole-pixel box around the drawn text, for a baseline starting at (0, 0). */
    public void getTextBounds(String text, int start, int end, Rect bounds) {
        float[] m = measure(text.substring(start, end));
        bounds.set((int) Math.floor(m[6]), (int) Math.floor(m[7]), (int) Math.ceil(m[8]), (int) Math.ceil(m[9]));
    }
}
