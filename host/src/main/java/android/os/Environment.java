// SPDX-License-Identifier: MPL-2.0
// Shūkan: the host has no external storage; android.net.Uri only asks about it when it
// canonicalises file:// URIs.
package android.os;

import java.io.File;

public final class Environment {
    private Environment() {
    }

    public static boolean isExternalStorageEmulated() {
        return false;
    }

    public static File getExternalStorageDirectory() {
        return new File("/");
    }

    public static File getLegacyExternalStorageDirectory() {
        return new File("/");
    }
}
