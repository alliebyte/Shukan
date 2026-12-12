// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal stand-in for android.content.ContextWrapper.
package android.content;

import android.content.res.Resources;
import java.io.File;

public class ContextWrapper extends Context {
    private Context base;

    public ContextWrapper() {
    }

    public ContextWrapper(Context base) {
        this.base = base;
    }

    protected void attachBaseContext(Context base) {
        this.base = base;
    }

    public Context getBaseContext() {
        return base;
    }

    @Override
    public Resources getResources() {
        return base == null ? super.getResources() : base.getResources();
    }

    @Override
    public SharedPreferences getSharedPreferences(String name, int mode) {
        return base.getSharedPreferences(name, mode);
    }

    @Override
    public Context getApplicationContext() {
        return base.getApplicationContext();
    }

    @Override
    public String getPackageName() {
        return base.getPackageName();
    }

    @Override
    public File getCacheDir() {
        return base.getCacheDir();
    }

    @Override
    public File getFilesDir() {
        return base.getFilesDir();
    }

    @Override
    public void startActivity(Intent intent) {
        base.startActivity(intent);
    }
}
