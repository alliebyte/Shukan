// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for android.widget.EditText. It is the parameter type of
// EditTextPreference.OnBindEditTextListener and the field settings code binds a hint, a
// text watcher and input settings onto; the host never shows a settings dialog (that UI
// will be native SwiftUI in a later milestone), so it only keeps state: the text (handed
// out as an Editable over the same characters, with watchers called on setText as on
// Android), the hint, the input type and the scrolling flag. selectAll has no selection
// to move and does nothing.
package android.widget;

import android.content.Context;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.View;
import java.util.ArrayList;
import java.util.List;

public class EditText extends View {
    private final StringBuilder text = new StringBuilder();
    private final List<TextWatcher> textWatchers = new ArrayList<>();
    private CharSequence hint;
    private int inputType;
    private boolean horizontallyScrolling;

    public EditText() {
        super();
    }

    public EditText(Context context) {
        super(context);
    }

    public Editable getText() {
        return new EditableText();
    }

    public void setText(CharSequence text) {
        String before = this.text.toString();
        String changed = text == null ? "" : text.toString();
        for (TextWatcher watcher : new ArrayList<>(textWatchers)) {
            watcher.beforeTextChanged(before, 0, before.length(), changed.length());
        }
        this.text.setLength(0);
        this.text.append(changed);
        for (TextWatcher watcher : new ArrayList<>(textWatchers)) {
            watcher.onTextChanged(changed, 0, before.length(), changed.length());
            watcher.afterTextChanged(getText());
        }
    }

    public void addTextChangedListener(TextWatcher watcher) {
        if (watcher != null) {
            textWatchers.add(watcher);
        }
    }

    public void removeTextChangedListener(TextWatcher watcher) {
        textWatchers.remove(watcher);
    }

    public CharSequence getHint() {
        return hint;
    }

    public void setHint(CharSequence hint) {
        this.hint = hint;
    }

    public void setInputType(int type) {
        this.inputType = type;
    }

    public int getInputType() {
        return inputType;
    }

    public void setHorizontallyScrolling(boolean scrolling) {
        this.horizontallyScrolling = scrolling;
    }

    public boolean isHorizontallyScrolling() {
        return horizontallyScrolling;
    }

    public void selectAll() {
    }

    // An Editable over the field's current text, so its toString is the text and a
    // watcher holding onto it sees later edits, as on Android.
    private class EditableText implements Editable {
        @Override
        public int length() {
            return text.length();
        }

        @Override
        public char charAt(int index) {
            return text.charAt(index);
        }

        @Override
        public CharSequence subSequence(int start, int end) {
            return text.subSequence(start, end);
        }

        @Override
        public String toString() {
            return text.toString();
        }
    }
}
