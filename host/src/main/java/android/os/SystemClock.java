// SPDX-License-Identifier: MPL-2.0
// Shūkan: a minimal android.os.SystemClock on System.nanoTime(). The version copied from
// Suwayomi read the VM's uptime through java.lang.management, which needs a native library
// that the iPhone build does not have. Extensions only use differences between readings
// (timeouts, rate limits), so "time since the host started" serves for Android's "time
// since boot".
package android.os;

public final class SystemClock {
    private static final long START_NANOS = System.nanoTime();

    private SystemClock() {
    }

    /** Waits at least the given number of milliseconds, even if interrupted. */
    public static void sleep(long ms) {
        long start = uptimeMillis();
        long duration = ms;
        boolean interrupted = false;
        while (duration > 0) {
            try {
                Thread.sleep(duration);
            } catch (InterruptedException e) {
                interrupted = true;
            }
            duration = start + ms - uptimeMillis();
        }
        if (interrupted) {
            Thread.currentThread().interrupt();
        }
    }

    public static boolean setCurrentTimeMillis(long millis) {
        return false;
    }

    /** Milliseconds since the host started. */
    public static long uptimeMillis() {
        return (System.nanoTime() - START_NANOS) / 1_000_000L;
    }

    /** Milliseconds since the host started. */
    public static long elapsedRealtime() {
        return uptimeMillis();
    }

    /** Nanoseconds since the host started. */
    public static long elapsedRealtimeNanos() {
        return System.nanoTime() - START_NANOS;
    }

    public static long currentThreadTimeMillis() {
        return uptimeMillis();
    }

    public static long currentThreadTimeMicro() {
        return elapsedRealtimeNanos() / 1000L;
    }

    public static long currentTimeMicro() {
        return System.currentTimeMillis() * 1000L;
    }
}
