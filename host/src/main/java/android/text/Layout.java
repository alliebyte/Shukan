// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.Layout, laid-out lines of plain text (left-to-right). The lines are made by
// StaticLayout; this class keeps them and draws them.
package android.text;

import android.graphics.Canvas;
import android.graphics.Paint;

public abstract class Layout {
    public enum Alignment {
        ALIGN_NORMAL,
        ALIGN_OPPOSITE,
        ALIGN_CENTER,
        ALIGN_LEFT,
        ALIGN_RIGHT,
    }

    public static final int BREAK_STRATEGY_SIMPLE = 0;
    public static final int BREAK_STRATEGY_HIGH_QUALITY = 1;
    public static final int BREAK_STRATEGY_BALANCED = 2;
    public static final int HYPHENATION_FREQUENCY_NONE = 0;
    public static final int HYPHENATION_FREQUENCY_NORMAL = 1;
    public static final int HYPHENATION_FREQUENCY_FULL = 2;
    public static final int JUSTIFICATION_MODE_NONE = 0;
    public static final int JUSTIFICATION_MODE_INTER_WORD = 1;
    public static final int DIR_LEFT_TO_RIGHT = 1;
    public static final int DIR_RIGHT_TO_LEFT = -1;

    private final CharSequence text;
    private final TextPaint paint;
    private final int width;
    private final Alignment alignment;
    private final float spacingMult;
    private final float spacingAdd;

    // Filled by the subclass. Offsets are into getText(), which may be longer than the laid-out range.
    int textEnd;
    int[] lineStart = new int[0];
    int[] lineEnd = new int[0];
    int[] lineTop = new int[1];
    int[] lineDescent = new int[0];
    float[] lineWidth = new float[0];

    protected Layout(CharSequence text, TextPaint paint, int width, Alignment align, float spacingMult, float spacingAdd) {
        if (width < 0) {
            throw new IllegalArgumentException("Layout: " + width + " < 0");
        }
        this.text = text;
        this.paint = paint;
        this.width = width;
        this.alignment = align == null ? Alignment.ALIGN_NORMAL : align;
        this.spacingMult = spacingMult;
        this.spacingAdd = spacingAdd;
    }

    public final CharSequence getText() {
        return text;
    }

    public final TextPaint getPaint() {
        return paint;
    }

    public final int getWidth() {
        return width;
    }

    public final Alignment getAlignment() {
        return alignment;
    }

    public final float getSpacingMultiplier() {
        return spacingMult;
    }

    public final float getSpacingAdd() {
        return spacingAdd;
    }

    public int getLineCount() {
        return lineStart.length;
    }

    public int getHeight() {
        return lineTop[getLineCount()];
    }

    public int getLineTop(int line) {
        return lineTop[line];
    }

    public int getLineBottom(int line) {
        return lineTop[line + 1];
    }

    public int getLineBaseline(int line) {
        return lineTop[line + 1] - lineDescent[line];
    }

    public int getLineDescent(int line) {
        return lineDescent[line];
    }

    public int getLineAscent(int line) {
        return getLineTop(line) - getLineBaseline(line);
    }

    /** The first offset of a line; getLineStart(getLineCount()) is where the laid-out text ends, as on Android. */
    public int getLineStart(int line) {
        return line == lineStart.length ? textEnd : lineStart[line];
    }

    public int getLineEnd(int line) {
        return line == lineEnd.length ? textEnd : lineEnd[line];
    }

    public float getLineWidth(int line) {
        return lineWidth[line];
    }

    public float getLineLeft(int line) {
        return lineOffset(line);
    }

    public float getLineRight(int line) {
        return lineOffset(line) + lineWidth[line];
    }

    public float getLineMax(int line) {
        return lineWidth[line];
    }

    public int getLineForVertical(int vertical) {
        int line = 0;
        while (line < getLineCount() - 1 && lineTop[line + 1] <= vertical) {
            line++;
        }
        return line;
    }

    public int getParagraphDirection(int line) {
        return DIR_LEFT_TO_RIGHT;
    }

    public final Alignment getParagraphAlignment(int line) {
        return alignment;
    }

    private float lineOffset(int line) {
        switch (alignment) {
            case ALIGN_OPPOSITE:
            case ALIGN_RIGHT:
                return width - lineWidth[line];
            case ALIGN_CENTER:
                return (float) Math.floor((width - lineWidth[line]) / 2);
            default:
                return 0;
        }
    }

    public static float getDesiredWidth(CharSequence source, TextPaint paint) {
        float max = 0;
        for (String paragraph : source.toString().split("\n", -1)) {
            max = Math.max(max, paint.measureText(paragraph));
        }
        return max;
    }

    public void draw(Canvas canvas) {
        Paint linePaint = new Paint(paint);
        linePaint.setTextAlign(Paint.Align.LEFT);
        String s = text.toString();
        for (int line = 0; line < getLineCount(); line++) {
            String part = stripTrailing(s.substring(lineStart[line], lineEnd[line]));
            if (!part.isEmpty()) {
                canvas.drawText(part, lineOffset(line), getLineBaseline(line), linePaint);
            }
        }
    }

    static String stripTrailing(String s) {
        int end = s.length();
        while (end > 0 && Character.isWhitespace(s.charAt(end - 1))) {
            end--;
        }
        return s.substring(0, end);
    }
}
