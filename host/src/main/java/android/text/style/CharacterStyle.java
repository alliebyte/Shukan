// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.style.CharacterStyle, the base of spans that style characters.
package android.text.style;

import android.text.TextPaint;

public abstract class CharacterStyle {
    public abstract void updateDrawState(TextPaint tp);

    public CharacterStyle getUnderlying() {
        return this;
    }
}
