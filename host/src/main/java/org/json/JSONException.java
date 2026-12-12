// SPDX-License-Identifier: MPL-2.0
// Shūkan's stand-in for Android's org.json.JSONException.
package org.json;

public class JSONException extends Exception {

    private static final long serialVersionUID = 1L;

    public JSONException(String message) {
        super(message);
    }

    public JSONException(String message, Throwable cause) {
        super(message, cause);
    }

    public JSONException(Throwable cause) {
        super(cause);
    }
}
