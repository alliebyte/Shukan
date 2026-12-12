// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.style.MetricAffectingSpan, the base of spans that change text metrics (a
// typeface, a size).
package android.text.style;

import android.text.TextPaint;

public abstract class MetricAffectingSpan extends CharacterStyle implements UpdateLayout {
    public abstract void updateMeasureState(TextPaint textPaint);

    @Override
    public MetricAffectingSpan getUnderlying() {
        return this;
    }
}
