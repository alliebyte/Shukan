// SPDX-License-Identifier: MPL-2.0
package eu.kanade.tachiyomi.network.interceptor

import okhttp3.Interceptor
import okhttp3.Response
import shukan.host.bridge.CallState

/**
 * Lets `host.cancel` stop a network call that an extension is blocked on: while a bridge call's
 * work runs on this thread, every OkHttp call it starts is registered with the bridge call, so
 * cancelling the bridge call cancels them. Keep the call registered for reads after the response
 * headers arrive. Calls made through `await()` register on the calling thread before enqueueing.
 */
internal class CancellationInterceptor : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val state = CallState.current.get() ?: return chain.proceed(chain.request())
        state.track(chain.call())
        return chain.proceed(chain.request())
    }
}
