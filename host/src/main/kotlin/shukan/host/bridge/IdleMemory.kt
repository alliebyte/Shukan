// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Gives memory back once the app stops calling. The heap only grows while there is work: a page
 * that is put together from pieces leaves tens of megabytes of garbage. With
 * `-XX:+IdleTuningGcOnIdle` (ShukanJava.c) an explicit collection also returns the free pages of
 * the heap to the system.
 */
internal object IdleMemory {
    /** How long to wait after the last call: with much garbage, and with little (a collection has its price too). */
    private const val SOON_MS = 2_000L
    private const val LATER_MS = 15_000L
    private const val MUCH_BYTES = 12L * 1024 * 1024

    @Volatile
    private var lastCall = 0L

    @Volatile
    private var usedAfterCollection = 0L
    private val waiting = AtomicBoolean()

    /** Call after every bridge call. Costs next to nothing while a collection is already planned. */
    fun callEnded() {
        lastCall = System.nanoTime()
        if (!waiting.compareAndSet(false, true)) return
        HostThreads.scope.launch {
            while (true) {
                val pause = if (used() - usedAfterCollection > MUCH_BYTES) SOON_MS else LATER_MS
                val left = pause - (System.nanoTime() - lastCall) / 1_000_000
                if (left <= 0 && HostState.calls.isEmpty()) break
                delay(left.coerceIn(SOON_MS / 4, SOON_MS))
            }
            waiting.set(false)
            System.gc()
            usedAfterCollection = used()
        }
    }

    private fun used() = Runtime.getRuntime().run { totalMemory() - freeMemory() }
}
