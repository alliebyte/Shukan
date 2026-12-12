// SPDX-License-Identifier: MPL-2.0
package shukan.host

import okhttp3.Call
import okhttp3.Interceptor
import okhttp3.Response
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.nio.channels.FileLock
import java.util.concurrent.ConcurrentHashMap

/**
 * Per-host pacing for the compatibility sweep only (tools/sweep.sh with SWEEP_WORKERS). Off unless the
 * system property [DIRECTORY_PROPERTY] is set, which the app, the Mac command line tool and the
 * contract tests never do; then [NetworkHelper][eu.kanade.tachiyomi.network.NetworkHelper] does not
 * add it at all.
 *
 * It is a network interceptor, so it sees every request OkHttp really sends, including each redirect
 * and retry, under the host of that request. Requests to the same host start at least [gapMs] apart,
 * across every thread and every process that shares [directory]: each host has a small file there
 * holding the time the last request to it was let through. A request is let through only when, under
 * that file's lock, the last one is at least [gapMs] old; otherwise it waits (at most 100 ms at a
 * time) and looks again. Nothing is booked ahead, so waiters that wake up late together (a process
 * that was paused, a Mac that was asleep) still go one gap apart. Different hosts never wait for
 * each other. Every wait, including for the lock, ends early when the call is cancelled.
 *
 * It covers what goes through OkHttp clients built from the host's client (`client.newBuilder()`
 * keeps network interceptors). A client an extension builds from scratch, or any other transport,
 * is not paced.
 */
class SweepPacingInterceptor(
    private val directory: File,
    private val gapMs: Long,
) : Interceptor {
    init {
        directory.mkdirs()
    }

    private val locks = ConcurrentHashMap<String, Any>()

    override fun intercept(chain: Interceptor.Chain): Response {
        val host = chain.request().url.host
        while (true) {
            val wait = tryAdmit(host, chain.call())
            if (wait <= 0) break
            pause(minOf(wait, 100), chain.call())
        }
        return chain.proceed(chain.request())
    }

    /**
     * Lets a request to [host] through if the last one is at least [gapMs] old, recording now as the
     * last; returns 0 then. Otherwise returns how many milliseconds are left and records nothing.
     */
    fun tryAdmit(host: String, call: Call? = null): Long {
        val key = host.lowercase()
        // A file lock is held per process, so threads of one process take turns here first.
        synchronized(locks.computeIfAbsent(key) { Any() }) {
            RandomAccessFile(File(directory, fileName(key)), "rw").use { file ->
                lock(file, call).use {
                    val now = System.currentTimeMillis()
                    if (file.length() >= 8) {
                        val last = file.readLong()
                        // A last time far in the future means the clock was set back: do not wait for it.
                        val left = last + gapMs - now
                        if (left > 0 && last <= now + gapMs) return left
                    }
                    file.seek(0)
                    file.writeLong(now)
                    return 0
                }
            }
        }
    }

    /** The file's lock, waited for in short steps so a cancelled call does not stay stuck behind it. */
    private fun lock(file: RandomAccessFile, call: Call?): FileLock {
        while (true) {
            file.channel.tryLock()?.let { return it }
            pause(5, call)
        }
    }

    private fun pause(ms: Long, call: Call?) {
        if (call?.isCanceled() == true) throw IOException("Canceled")
        try {
            Thread.sleep(ms)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            throw InterruptedIOException("interrupted while waiting for the sweep's per-host gap")
        }
        if (call?.isCanceled() == true) throw IOException("Canceled")
    }

    companion object {
        const val DIRECTORY_PROPERTY = "shukan.sweep.pacingDir"
        const val GAP_PROPERTY = "shukan.sweep.hostGapMs"
        const val DEFAULT_GAP_MS = 1500L

        /** The interceptor if the sweep asked for pacing, otherwise null. */
        fun fromSystemProperties(): SweepPacingInterceptor? {
            val directory = System.getProperty(DIRECTORY_PROPERTY)?.takeIf { it.isNotBlank() } ?: return null
            val gap = System.getProperty(GAP_PROPERTY)?.toLongOrNull() ?: DEFAULT_GAP_MS
            return SweepPacingInterceptor(File(directory), gap)
        }

        fun isEnabled(): Boolean = !System.getProperty(DIRECTORY_PROPERTY).isNullOrBlank()

        private fun fileName(host: String) = host.replace(Regex("[^a-z0-9.-]"), "_") + ".gap"
    }
}
