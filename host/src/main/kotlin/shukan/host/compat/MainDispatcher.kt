// SPDX-License-Identifier: MPL-2.0
@file:OptIn(InternalCoroutinesApi::class)

package shukan.host.compat

import kotlinx.coroutines.InternalCoroutinesApi
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.internal.MainDispatcherFactory
import shukan.host.MainThread
import kotlin.coroutines.CoroutineContext

/**
 * `Dispatchers.Main` for extensions (Android's is the main looper; extensions that drive a WebView
 * switch to it). Runs on the host's stand-in main thread ([MainThread]), shared with `android.os.Handler`
 * and the WebView callbacks. Found by kotlinx.coroutines through
 * META-INF/services/kotlinx.coroutines.internal.MainDispatcherFactory.
 */
class HostMainDispatcherFactory : MainDispatcherFactory {
    override val loadPriority: Int get() = 0

    override fun createDispatcher(allFactories: List<MainDispatcherFactory>): MainCoroutineDispatcher = HostMainDispatcher(isImmediate = false)
}

private class HostMainDispatcher(
    private val isImmediate: Boolean,
) : MainCoroutineDispatcher() {
    override val immediate: MainCoroutineDispatcher
        get() = if (isImmediate) this else IMMEDIATE

    override fun isDispatchNeeded(context: CoroutineContext): Boolean = !isImmediate || !MainThread.isCurrent()

    override fun dispatch(
        context: CoroutineContext,
        block: Runnable,
    ) {
        MainThread.EXECUTOR.execute(block)
    }

    override fun toString(): String = if (isImmediate) "Dispatchers.Main.immediate" else "Dispatchers.Main"

    private companion object {
        val IMMEDIATE = HostMainDispatcher(isImmediate = true)
    }
}
