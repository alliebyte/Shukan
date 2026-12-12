// SPDX-License-Identifier: MPL-2.0
// Shūkan: the plain fields of android.content.pm.ApplicationInfo that extensions read.
package android.content.pm;

public class ApplicationInfo {
    public static final int FLAG_SYSTEM = 1;
    public static final int FLAG_DEBUGGABLE = 1 << 1;

    public int flags;
    public int targetSdkVersion = 34;
    public int minSdkVersion = 26;
    public String packageName;
    public String name;
    public String dataDir;
    public String sourceDir;
    public String nativeLibraryDir;
    public boolean enabled = true;
}
