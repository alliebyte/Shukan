// SPDX-License-Identifier: MPL-2.0
package shukan.host

/**
 * System properties Android's runtime defines and extensions read directly, which a desktop or
 * embedded Java does not have. Extensions do `System.getProperty("http.agent")!!` for their
 * User-Agent header, and get a NullPointerException when it is missing.
 */
object AndroidSystemProperties {
    /** What Android's `http.agent` looks like, filled with the values of our `android.os.Build`. */
    val httpAgent: String
        get() =
            "Dalvik/2.1.0 (Linux; U; Android ${android.os.Build.VERSION.RELEASE}; " +
                "${android.os.Build.MODEL} Build/${android.os.Build.ID})"

    /** Defines the properties that are not set yet. Safe to call more than once. */
    @Synchronized
    fun install() {
        if (System.getProperty("http.agent").isNullOrEmpty()) {
            System.setProperty("http.agent", httpAgent)
        }
    }
}
