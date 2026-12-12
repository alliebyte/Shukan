// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for android.text.Editable. It is only the text an edit field
// hands to a TextWatcher (and what getText returns), so it carries the characters and
// nothing else: its toString is the field's text, which is all the calling code reads.
package android.text;

public interface Editable extends CharSequence {
}
