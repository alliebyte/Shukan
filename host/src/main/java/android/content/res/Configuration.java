// SPDX-License-Identifier: MPL-2.0
package android.content.res;

/** The host reports a normal, light UI to extensions that inspect the Android configuration. */
public class Configuration {
    public static final int UI_MODE_TYPE_NORMAL = 0x01;
    public static final int UI_MODE_NIGHT_MASK = 0x30;
    public static final int UI_MODE_NIGHT_NO = 0x10;

    public int uiMode = UI_MODE_TYPE_NORMAL | UI_MODE_NIGHT_NO;
}
