// SPDX-License-Identifier: MPL-2.0
// Shūkan: the part of android.os.Handler that runs work later: post and postDelayed, on the host's
// stand-in main thread (shukan.host.MainThread), which Dispatchers.Main and the WebView callbacks share.
package android.os;

import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

public class Handler {
    private static final ScheduledExecutorService EXECUTOR = shukan.host.MainThread.EXECUTOR;

    private final Looper looper;

    public Handler() {
        this(Looper.getMainLooper());
    }

    public Handler(Looper looper) {
        this.looper = looper;
    }

    public Looper getLooper() {
        return looper;
    }

    public final boolean post(Runnable r) {
        EXECUTOR.execute(r);
        return true;
    }

    public final boolean postDelayed(Runnable r, long delayMillis) {
        EXECUTOR.schedule(r, Math.max(0, delayMillis), TimeUnit.MILLISECONDS);
        return true;
    }
}
