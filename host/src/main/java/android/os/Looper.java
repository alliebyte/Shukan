// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.os.Looper without a message queue. The host has no main thread loop; Handler
// (below) runs posted work on a small background thread instead.
package android.os;

public final class Looper {
    private static final Looper MAIN = new Looper();

    private Looper() {
    }

    public static Looper getMainLooper() {
        return MAIN;
    }

    public static Looper myLooper() {
        return MAIN;
    }

    public static void prepare() {
    }

    public static void loop() {
    }

    public Thread getThread() {
        return Thread.currentThread();
    }

    public boolean isCurrentThread() {
        return true;
    }
}
