// SPDX-License-Identifier: MPL-2.0
package shukan.host

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * The Android `Application` that extensions expect to find through Injekt. They use it to
 * reach their preferences, and sometimes the app's cache and files folders.
 */
class HostApplication(
    private val dataDirectory: File,
) : Application() {
    private val preferences = ConcurrentHashMap<String, SharedPreferences>()
    private val sharedPrefsDir: File get() = File(dataDirectory, "shared_prefs")

    override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
        preferences.getOrPut(name) {
            FileSharedPreferences(File(sharedPrefsDir, FileSharedPreferences.encodeFileName(name)))
        }

    override fun getApplicationContext(): Context = this

    override fun getPackageName(): String = "com.shukanreader.app"

    override fun getCacheDir(): File = File(dataDirectory, "cache").also { it.mkdirs() }

    override fun getFilesDir(): File = File(dataDirectory, "files").also { it.mkdirs() }
}
