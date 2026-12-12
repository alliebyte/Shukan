// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal stand-in for android.content.Context with Android's signatures.
// Mihon extensions are compiled against Android's API, so the names and signatures must
// match; only the methods extensions actually use are here. Add more when one needs them.
package android.content;

import android.content.res.Resources;
import java.io.File;

public abstract class Context {
    public static final int MODE_PRIVATE = 0;

    private final Resources resources = new Resources();

    public Resources getResources() {
        return resources;
    }

    public abstract SharedPreferences getSharedPreferences(String name, int mode);

    public abstract Context getApplicationContext();

    public abstract String getPackageName();

    public abstract File getCacheDir();

    public abstract File getFilesDir();

    public android.content.pm.ApplicationInfo getApplicationInfo() {
        android.content.pm.ApplicationInfo info = new android.content.pm.ApplicationInfo();
        info.packageName = getPackageName();
        info.dataDir = getFilesDir().getParent();
        return info;
    }

    public void startActivity(Intent intent) {
        throw new ActivityNotFoundException("No activity can handle " + intent);
    }
}
