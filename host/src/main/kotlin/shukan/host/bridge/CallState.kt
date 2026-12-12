// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import okhttp3.Call
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * One call in flight, so that `host.cancel` can stop it for real.
 *
 * Cancelling a coroutine cannot interrupt a thread that is blocked in a network read, and many
 * extensions (everything written against the older Rx API) read the network that way. So a call
 * is stopped from three sides: its coroutine is cancelled, the waiting thread returns at once,
 * and every OkHttp call it started is cancelled, which closes the socket and frees the blocked
 * thread.
 */
internal class CallState {
    @Volatile
    var cancelled = false
        private set

    @Volatile
    var job: Job? = null
        set(value) {
            field = value
            // `host.cancel` can arrive between registering the call and starting its work.
            if (cancelled) value?.cancel()
        }

    private val networkCalls = ConcurrentHashMap.newKeySet<Call>()

    fun cancel() {
        cancelled = true
        job?.cancel()
        networkCalls.forEach { it.cancel() }
        networkCalls.clear()
    }

    fun track(call: Call) {
        if (cancelled) {
            call.cancel()
            return
        }
        networkCalls.add(call)
        if (cancelled) {
            networkCalls.remove(call)
            call.cancel()
        }
    }

    companion object {
        /** The call whose work is running on this thread (set around the extension's code). */
        val current = ThreadLocal<CallState?>()
    }
}

/**
 * The threads extension code runs on. Their stacks are large because extension code (Jsoup, JSON
 * parsing) recurses deeply, and the host's own work must not depend on which thread the app
 * happened to call from.
 */
internal object HostThreads {
    private const val STACK_SIZE = 16L * 1024 * 1024
    private val counter = AtomicInteger()

    private val executor =
        Executors.newCachedThreadPool { task ->
            Thread(null, task, "shukan-host-${counter.incrementAndGet()}", STACK_SIZE).apply { isDaemon = true }
        }

    val scope = CoroutineScope(SupervisorJob() + executor.asCoroutineDispatcher())
}
