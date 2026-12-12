// SPDX-License-Identifier: MPL-2.0
// Shūkan: app.cash.quickjs.QuickJs (the JavaScript engine Mihon gives extensions) on JavaScriptCore,
// through the native backend (shukan.host.natives.Natives). What extensions call is covered:
// create(), evaluate(script[, fileName]) and close(). Results come back as QuickJs returns them:
// null, Boolean, Integer (whole numbers that fit), Double, String or Object[] for arrays; other
// objects come back as null. A JavaScript error throws QuickJsException. Error messages are
// JavaScriptCore's, not QuickJS's. compile/execute (QuickJS bytecode) and the Java interface
// bindings (set/get) are not provided.
package app.cash.quickjs;

import java.io.Closeable;
import java.lang.ref.Cleaner;
import shukan.host.natives.Natives;

public final class QuickJs implements Closeable {
    private static final Cleaner CLEANER = Cleaner.create();

    /** Owns the native context, so an instance that is never closed is still released once unreachable. */
    private static final class Context implements Runnable {
        long handle;

        Context(long handle) {
            this.handle = handle;
        }

        @Override
        public synchronized void run() {
            if (handle != 0) {
                Natives.jsClose(handle);
                handle = 0;
            }
        }
    }

    private final Context context;
    private final Cleaner.Cleanable cleanable;

    private QuickJs(long handle) {
        context = new Context(handle);
        cleanable = CLEANER.register(this, context);
    }

    public static QuickJs create() {
        return new QuickJs(Natives.jsCreate());
    }

    public Object evaluate(String script, String fileName) {
        if (script == null) throw new NullPointerException("script");
        synchronized (context) {
            if (context.handle == 0) {
                throw new IllegalStateException("QuickJs instance was closed");
            }
            return Natives.jsEvaluate(context.handle, script, fileName);
        }
    }

    public Object evaluate(String script) {
        return evaluate(script, "?");
    }

    @Override
    public void close() {
        cleanable.clean();
    }
}
