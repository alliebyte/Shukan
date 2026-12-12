// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import eu.kanade.tachiyomi.network.NetworkHelper
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get

/** Defaults the WebView stand-in reports. */
object WebDefaults {
    private const val FALLBACK =
        "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Mobile Safari/537.36"

    @JvmStatic
    fun userAgent(): String =
        try {
            Injekt.get<NetworkHelper>().defaultUserAgentProvider()
        } catch (_: Throwable) {
            FALLBACK
        }
}
