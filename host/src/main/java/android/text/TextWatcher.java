// SPDX-License-Identifier: MPL-2.0
// Shūkan: a data-only stand-in for android.text.TextWatcher. Extensions register one on a
// settings-dialog edit field to enable its OK button while the text is valid; the host never
// shows such a dialog, so this is only the callback shape their code links and registers
// against (EditText invokes it on setText, for fidelity).
package android.text;

public interface TextWatcher {
    void beforeTextChanged(CharSequence s, int start, int count, int after);

    void onTextChanged(CharSequence s, int start, int before, int count);

    void afterTextChanged(Editable s);
}
