// SPDX-License-Identifier: MPL-2.0
// Shūkan's version of Mihon's AppInfo, which a few extensions ask for by name.
package eu.kanade.tachiyomi

object AppInfo {
    fun getVersionCode(): Int = 1

    fun getVersionName(): String = "0.1.3"

    /** The image types the app's reader can show. */
    fun getSupportedImageMimeTypes(): List<String> =
        listOf("image/jpeg", "image/png", "image/gif", "image/webp", "image/heif", "image/avif")
}
