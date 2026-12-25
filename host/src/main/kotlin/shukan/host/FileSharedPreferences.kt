// SPDX-License-Identifier: MPL-2.0
package shukan.host

import android.content.SharedPreferences
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.io.File
import java.io.IOException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Persistent [SharedPreferences] backed by one typed JSON file on disk.
 *
 * Each stored key carries its Java type tag (`string`, `boolean`, `int`, `long`, `float`,
 * `stringSet`) so `Int` vs `Long` vs `Float` survive reloads without ambiguity. Writes go through
 * a sibling `.tmp` file and an atomic rename so a crash never leaves a half-written file.
 */
class FileSharedPreferences(
    private val file: File,
) : SharedPreferences {
    private val values = LinkedHashMap<String, Any>()
    private val listeners = LinkedHashSet<SharedPreferences.OnSharedPreferenceChangeListener>()

    /** The file is there but could not be read, so [values] lacks what it holds. */
    private var unread = false

    /** Removals made while [unread]: they also count against what the file holds. */
    private val removed = HashSet<String>()
    private var cleared = false

    init {
        values.putAll(loadFromDisk())
    }

    @Synchronized
    override fun getAll(): MutableMap<String, *> {
        val copy = LinkedHashMap<String, Any>(values.size)
        for ((key, value) in values) {
            copy[key] = if (value is Set<*>) value.toSet() else value
        }
        return copy
    }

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

    override fun edit(): SharedPreferences.Editor = FileEditor()

    @Synchronized
    override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) {
        listeners += listener
    }

    @Synchronized
    override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) {
        listeners -= listener
    }

    private fun loadFromDisk(): Map<String, Any> {
        val stored = LinkedHashMap<String, Any>()
        unread = false
        if (!file.isFile) return stored
        val text =
            try {
                file.readText(Charsets.UTF_8)
            } catch (_: IOException) {
                unread = true
                return stored
            }
        val root =
            try {
                Json.parseToJsonElement(text) as? JsonObject ?: return stored
            } catch (_: IllegalArgumentException) {
                return stored // damaged: replaced at the next write
            }
        for ((key, element) in root) {
            val entry = element as? JsonObject ?: continue
            val type = (entry["type"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: continue
            val raw = entry["value"] ?: continue
            val decoded: Any? =
                when (type) {
                    "string" -> (raw as? JsonPrimitive)?.takeIf { it.isString }?.content
                    "boolean" -> (raw as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
                    "int" -> (raw as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull?.takeIf { it in Int.MIN_VALUE..Int.MAX_VALUE }?.toInt()
                    "long" -> (raw as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull
                    "float" -> {
                        val p = raw as? JsonPrimitive
                        if (p == null) null
                        else if (p.isString) p.content.toFloatOrNull()
                        else p.doubleOrNull?.toFloat()
                    }
                    "stringSet" -> {
                        val array = raw as? JsonArray
                        if (array != null && array.all { it is JsonPrimitive && it.isString }) {
                            array.map { (it as JsonPrimitive).content }.toSet()
                        } else {
                            null
                        }
                    }
                    else -> null
                }
            if (decoded != null) stored[key] = decoded
        }
        return stored
    }

    private fun recoverLocked() {
        val stored = loadFromDisk()
        if (unread) return
        if (!cleared) stored.forEach { (key, value) -> if (key !in removed) values.putIfAbsent(key, value) }
        removed.clear()
        cleared = false
    }

    private fun saveToDiskLocked(): Boolean {
        if (unread) return false // what the file holds would be lost
        val document =
            buildJsonObject {
                for ((key, value) in values) {
                    put(
                        key,
                        buildJsonObject {
                            when (value) {
                                is String -> {
                                    put("type", "string")
                                    put("value", value)
                                }
                                is Boolean -> {
                                    put("type", "boolean")
                                    put("value", value)
                                }
                                is Int -> {
                                    put("type", "int")
                                    put("value", value)
                                }
                                is Long -> {
                                    put("type", "long")
                                    put("value", value)
                                }
                                is Float -> {
                                    put("type", "float")
                                    if (value.isFinite()) put("value", value) else put("value", value.toString())
                                }
                                is Set<*> -> {
                                    put("type", "stringSet")
                                    @Suppress("UNCHECKED_CAST")
                                    val sorted = (value as Set<String>).sorted()
                                    put("value", JsonArray(sorted.map { JsonPrimitive(it) }))
                                }
                            }
                        },
                    )
                }
            }
        val parent = file.parentFile
        if (parent != null && !parent.exists() && !parent.mkdirs() && !parent.isDirectory) {
            return false
        }
        val temporary = File(file.path + ".tmp")
        return try {
            temporary.writeText(prettyJson.encodeToString(JsonObject.serializer(), document) + "\n", Charsets.UTF_8)
            try {
                Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
            true
        } catch (_: IOException) {
            temporary.delete()
            false
        }
    }

    private inner class FileEditor : SharedPreferences.Editor {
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
            val written: Boolean
            synchronized(this@FileSharedPreferences) {
                if (!clearFirst && pending.isEmpty()) return true
                if (unread) recoverLocked()
                if (clearFirst) {
                    changed += values.keys
                    values.clear()
                }
                for ((key, value) in pending) {
                    if (value == null) values.remove(key) else values[key] = value
                    changed += key
                }
                if (unread) {
                    cleared = cleared || clearFirst
                    for ((key, value) in pending) if (value == null) removed += key
                }
                // As on Android: an editor that is used again starts without its earlier changes.
                pending.clear()
                clearFirst = false
                written = saveToDiskLocked()
                toNotify = listeners.toList()
            }
            for (key in changed) {
                for (listener in toNotify) listener.onSharedPreferenceChanged(this@FileSharedPreferences, key)
            }
            return written
        }

        override fun apply() {
            commit()
        }
    }

    companion object {
        private val prettyJson = Json { prettyPrint = true }

        /**
         * Turns a `SharedPreferences` name into a safe, bijective file name under `shared_prefs/`.
         * Ordinary names like `source_1234567890` stay readable; anything outside `[A-Za-z0-9_-]`
         * is percent-encoded as UTF-8 hex bytes so path separators or `..` can never escape.
         */
        fun encodeFileName(name: String): String {
            if (name.isEmpty()) return "_empty.json"
            val out = StringBuilder(name.length + 5)
            for (b in name.toByteArray(Charsets.UTF_8)) {
                val c = b.toInt() and 0xFF
                val safe =
                    (c in 'A'.code..'Z'.code) ||
                        (c in 'a'.code..'z'.code) ||
                        (c in '0'.code..'9'.code) ||
                        c == '_'.code ||
                        c == '-'.code
                if (safe) {
                    out.append(c.toChar())
                } else {
                    out.append('%')
                    out.append(HEX[c ushr 4])
                    out.append(HEX[c and 0x0F])
                }
            }
            out.append(".json")
            return out.toString()
        }

        private const val HEX = "0123456789ABCDEF"
    }
}
