// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.text.Spannable, text whose spans can be changed.
package android.text;

public interface Spannable extends Spanned {
    void setSpan(Object what, int start, int end, int flags);

    void removeSpan(Object what);
}
