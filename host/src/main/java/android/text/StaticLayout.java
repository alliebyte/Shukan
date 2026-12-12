// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.StaticLayout: plain text wrapped to a width. Lines break at "\n" and where
// CoreText's line breaking puts them (Unicode rules, as on Android); line heights come from the
// font's metrics with Android's spacing rules (extra spacing between lines, not after the last;
// includePad adds the font's top and bottom). Spans, ellipsizing, hyphens and right-to-left
// paragraphs are not handled; fonts differ from Android's, so lines can break at other words.
package android.text;

import android.graphics.Paint;
import java.util.ArrayList;

public class StaticLayout extends Layout {
    public static final class Builder {
        private final CharSequence text;
        private final int start;
        private final int end;
        private final TextPaint paint;
        private final int width;
        private Alignment alignment = Alignment.ALIGN_NORMAL;
        private float spacingMult = 1.0f;
        private float spacingAdd = 0.0f;
        private boolean includePad = true;
        private int maxLines = Integer.MAX_VALUE;

        private Builder(CharSequence text, int start, int end, TextPaint paint, int width) {
            this.text = text;
            this.start = start;
            this.end = end;
            this.paint = paint;
            this.width = width;
        }

        public static Builder obtain(CharSequence source, int start, int end, TextPaint paint, int width) {
            return new Builder(source, start, end, paint, width);
        }

        public Builder setAlignment(Alignment alignment) {
            this.alignment = alignment;
            return this;
        }

        public Builder setLineSpacing(float spacingAdd, float spacingMult) {
            this.spacingAdd = spacingAdd;
            this.spacingMult = spacingMult;
            return this;
        }

        public Builder setIncludePad(boolean includePad) {
            this.includePad = includePad;
            return this;
        }

        public Builder setMaxLines(int maxLines) {
            this.maxLines = maxLines;
            return this;
        }

        public Builder setBreakStrategy(int breakStrategy) {
            return this;
        }

        public Builder setHyphenationFrequency(int hyphenationFrequency) {
            return this;
        }

        public Builder setJustificationMode(int justificationMode) {
            return this;
        }

        public Builder setUseLineSpacingFromFallbacks(boolean useLineSpacingFromFallbacks) {
            return this;
        }

        public Builder setText(CharSequence source) {
            return new Builder(source, 0, source.length(), paint, width)
                .setAlignment(alignment).setLineSpacing(spacingAdd, spacingMult).setIncludePad(includePad)
                .setMaxLines(maxLines);
        }

        public StaticLayout build() {
            return new StaticLayout(text, start, end, paint, width, alignment, spacingMult, spacingAdd, includePad,
                maxLines);
        }
    }

    public StaticLayout(CharSequence source, TextPaint paint, int width, Alignment align, float spacingmult,
                        float spacingadd, boolean includepad) {
        this(source, 0, source.length(), paint, width, align, spacingmult, spacingadd, includepad, Integer.MAX_VALUE);
    }

    public StaticLayout(CharSequence source, int bufstart, int bufend, TextPaint paint, int outerwidth,
                        Alignment align, float spacingmult, float spacingadd, boolean includepad) {
        this(source, bufstart, bufend, paint, outerwidth, align, spacingmult, spacingadd, includepad, Integer.MAX_VALUE);
    }

    /** Lays out source[start, end); getText() is the whole source and the line offsets are into it. */
    private StaticLayout(CharSequence source, int start, int end, TextPaint paint, int width, Alignment align,
                         float spacingMult, float spacingAdd, boolean includePad, int maxLines) {
        super(source, paint, width, align, spacingMult, spacingAdd);
        if (start < 0 || end > source.length() || start > end) {
            throw new IndexOutOfBoundsException("start " + start + ", end " + end + ", length " + source.length());
        }
        String text = source.toString();
        textEnd = end;
        ArrayList<int[]> ranges = new ArrayList<>();
        int paragraphStart = start;
        while (true) {
            int newline = text.indexOf('\n', paragraphStart);
            if (newline >= end) {
                newline = -1;
            }
            int paragraphEnd = newline < 0 ? end : newline;
            String paragraph = text.substring(paragraphStart, paragraphEnd);
            if (paragraph.isEmpty()) {
                ranges.add(new int[] {paragraphStart, paragraphEnd});
            } else {
                int lineStart = paragraphStart;
                for (int lineEnd : paint.shukanLineBreaks(paragraph, width)) {
                    ranges.add(new int[] {lineStart, paragraphStart + lineEnd});
                    lineStart = paragraphStart + lineEnd;
                }
            }
            if (newline < 0) break;
            // The newline belongs to the line before it.
            ranges.get(ranges.size() - 1)[1] = newline + 1;
            paragraphStart = newline + 1;
        }
        int count = Math.min(ranges.size(), Math.max(maxLines, 1));

        Paint.FontMetricsInt fm = paint.getFontMetricsInt();
        int lineHeight = fm.descent - fm.ascent;
        double extra = lineHeight * (spacingMult - 1) + spacingAdd;
        int extraInt = (int) (extra >= 0 ? extra + 0.5 : -(-extra + 0.5));

        lineStart = new int[count];
        lineEnd = new int[count];
        lineTop = new int[count + 1];
        lineDescent = new int[count];
        lineWidth = new float[count];
        int y = 0;
        for (int i = 0; i < count; i++) {
            lineStart[i] = ranges.get(i)[0];
            lineEnd[i] = ranges.get(i)[1];
            lineWidth[i] = paint.measureText(stripTrailing(text.substring(lineStart[i], lineEnd[i])));
            int above = (includePad && i == 0) ? fm.top : fm.ascent;
            int below = (includePad && i == count - 1) ? fm.bottom : fm.descent;
            int add = (i == count - 1) ? 0 : extraInt;
            lineTop[i] = y;
            y += below - above + add;
            lineDescent[i] = below + add;
        }
        lineTop[count] = y;
    }
}
