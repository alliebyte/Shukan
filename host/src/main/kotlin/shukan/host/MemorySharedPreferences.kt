// SPDX-License-Identifier: MPL-2.0
package shukan.host

import android.content.SharedPreferences

/**
 * Android's SharedPreferences, kept in memory. Extensions store their per-source settings
 * here (mirror domain, image quality, ...). Saving them to disk comes with the extension
 * settings screen; until then they live as long as the host does.
 */
class MemorySharedPreferences : SharedPreferences {
    private val values = LinkedHashMap<String, Any>()
    private val listeners = LinkedHashSet<SharedPreferences.OnSharedPreferenceChangeListener>()

    @Synchronized
    override fun getAll(): MutableMap<String, *> = LinkedHashMap(values)

    @Synchronized
    override fun getString(key: String, defValue: String?): String? = values[key] as? String ?: defValue

    @Suppress("UNCHECKED_CAST")
    @Synchronized
    override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? =
        (values[key] as? Set<String>)?.toMutableSet() ?: defValues

    @Synchronized
    override fun getInt(key: String, defValue: Int): Int = values[key] as? Int ?: defValue

    @Synchronized
    override fun getLong(key: String, defValue: Long): Long = values[key] as? Long ?: defValue

    @Synchronized
    override fun getFloat(key: String, defValue: Float): Float = values[key] as? Float ?: defValue

    @Synchronized
    override fun getBoolean(key: String, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue

    @Synchronized
    override fun contains(key: String): Boolean = values.containsKey(key)

    override fun edit(): SharedPreferences.Editor = MemoryEditor()

    @Synchronized
    override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) {
        listeners += listener
    }

    @Synchronized
    override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) {
        listeners -= listener
    }

    private inner class MemoryEditor : SharedPreferences.Editor {
        private val pending = LinkedHashMap<String, Any?>()
        private var clearFirst = false

        override fun putString(key: String, value: String?) = apply { pending[key] = value }

        override fun putStringSet(key: String, values: MutableSet<String>?) = apply { pending[key] = values?.toSet() }

        override fun putInt(key: String, value: Int) = apply { pending[key] = value }

        override fun putLong(key: String, value: Long) = apply { pending[key] = value }

        override fun putFloat(key: String, value: Float) = apply { pending[key] = value }

        override fun putBoolean(key: String, value: Boolean) = apply { pending[key] = value }

        override fun remove(key: String) = apply { pending[key] = null }

        override fun clear() = apply { clearFirst = true }

        override fun commit(): Boolean {
            val changed = LinkedHashSet<String>()
            val toNotify: List<SharedPreferences.OnSharedPreferenceChangeListener>
            synchronized(this@MemorySharedPreferences) {
                if (clearFirst) {
                    changed += values.keys
                    values.clear()
                }
                for ((key, value) in pending) {
                    if (value == null) values.remove(key) else values[key] = value
                    changed += key
                }
                // As on Android: an editor that is used again starts without its earlier changes.
                pending.clear()
                clearFirst = false
                toNotify = listeners.toList()
            }
            for (key in changed) {
                for (listener in toNotify) listener.onSharedPreferenceChanged(this@MemorySharedPreferences, key)
            }
            return true
        }

        override fun apply() {
            commit()
        }
    }
}
