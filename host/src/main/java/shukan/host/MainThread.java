// SPDX-License-Identifier: MPL-2.0
// Shūkan: the host's stand-in for Android's main thread. android.os.Handler, Dispatchers.Main and the
// android.webkit.WebView callbacks all run here, one task at a time, as on Android's main looper. It is
// an ordinary Java thread; the app's own main thread (UIKit) is never used for extension code.
package shukan.host;

import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;

public final class MainThread {
    private static volatile Thread thread;

    public static final ScheduledExecutorService EXECUTOR = Executors.newSingleThreadScheduledExecutor(runnable -> {
        Thread created = new Thread(runnable, "shukan-main");
        created.setDaemon(true);
        thread = created;
        return created;
    });

    private MainThread() {
    }

    /** Whether the caller is running on the host's main thread. */
    public static boolean isCurrent() {
        return Thread.currentThread() == thread;
    }
}
