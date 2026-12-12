// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal stand-in for android.content.ActivityNotFoundException.
package android.content;

public class ActivityNotFoundException extends RuntimeException {
    public ActivityNotFoundException() {
    }

    public ActivityNotFoundException(String message) {
        super(message);
    }
}
