// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import android.app.Application
import androidx.preference.CheckBoxPreference
import androidx.preference.DialogPreference
import androidx.preference.EditTextPreference
import androidx.preference.ListPreference
import androidx.preference.MultiSelectListPreference
import androidx.preference.Preference
import androidx.preference.PreferenceGroup
import androidx.preference.PreferenceScreen
import androidx.preference.TwoStatePreference
import eu.kanade.tachiyomi.source.ConfigurableSource
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import shukan.host.attachSourcePreferences
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get

/*
 * Per-extension settings (docs/bridge-contract.md sections 4 and 5).
 *
 * Each call builds a fresh PreferenceScreen attached to the source's persistent SharedPreferences
 * (`source_<id>`), runs `ConfigurableSource.setupPreferenceScreen`, and flattens the resulting
 * preference tree to JSON. `source.setPreference` validates the new value, runs the preference's
 * `OnPreferenceChangeListener`, persists on approval, and returns the screen's resulting state.
 */

internal fun buildPreferenceScreen(source: ConfigurableSource): PreferenceScreen {
    val app = Injekt.get<Application>()
    val sourceId = source.id.toString()
    val screen = PreferenceScreen(app)
    // Attach before setupPreferenceScreen so preferences added during setup immediately see
    // stored values (and screen.sharedPreferences is populated), and attach again after in case
    // an extension sets key or defaultValue after calling addPreference.
    screen.attachSourcePreferences(app, sourceId)
    inExtension { source.setupPreferenceScreen(screen) }
    screen.attachSourcePreferences(app, sourceId)
    return screen
}

internal fun PreferenceScreen.toPreferencesJson(): JsonArray {
    val result = mutableListOf<JsonObject>()
    collectPreferences(this, result)
    return JsonArray(result)
}

private fun collectPreferences(
    group: PreferenceGroup,
    out: MutableList<JsonObject>,
    ancestorVisible: Boolean = true,
) {
    for (i in 0 until group.preferenceCount) {
        val child = group.getPreference(i)
        val visible = ancestorVisible && child.isVisible
        if (child is PreferenceGroup) {
            val groupTitle = child.title?.toString()
            if (!groupTitle.isNullOrEmpty()) {
                out += child.toInfoJson(visible)
            }
            collectPreferences(child, out, visible)
        } else {
            out += child.toPreferenceJson(visible)
        }
    }
}

private fun Preference.toInfoJson(visible: Boolean): JsonObject {
    val summaryText = inExtension { summary?.toString() }
    return buildJsonObject {
        put("type", "info")
        key?.takeIf { it.isNotEmpty() }?.let { put("key", it) }
        title?.toString()?.let { put("title", it) }
        summaryText?.let { put("summary", it) }
        put("enabled", isEnabled)
        put("visible", visible)
    }
}

private fun Preference.toPreferenceJson(visible: Boolean): JsonObject {
    val summaryText = inExtension { summary?.toString() }
    return buildJsonObject {
        val type =
            when (this@toPreferenceJson) {
                is CheckBoxPreference -> "checkbox"
                is TwoStatePreference -> "switch"
                is EditTextPreference -> "text"
                is ListPreference -> "list"
                is MultiSelectListPreference -> "multiSelect"
                else -> "info"
            }
        put("type", type)
        key?.takeIf { it.isNotEmpty() }?.let { put("key", it) }
        title?.toString()?.let { put("title", it) }
        summaryText?.let { put("summary", it) }
        put("enabled", isEnabled)
        put("visible", visible)
        if (this@toPreferenceJson is DialogPreference) {
            dialogTitle?.toString()?.let { put("dialogTitle", it) }
            dialogMessage?.toString()?.let { put("dialogMessage", it) }
        }
        when (val pref = this@toPreferenceJson) {
            is TwoStatePreference -> put("value", pref.isChecked)
            is EditTextPreference -> pref.text?.let { put("value", it) }
            is ListPreference -> {
                put("entries", JsonArray(pref.entries.orEmpty().map { JsonPrimitive(it.toString()) }))
                put("entryValues", JsonArray(pref.entryValues.orEmpty().map { JsonPrimitive(it.toString()) }))
                pref.value?.let { put("value", it) }
            }
            is MultiSelectListPreference -> {
                put("entries", JsonArray(pref.entries.orEmpty().map { JsonPrimitive(it.toString()) }))
                put("entryValues", JsonArray(pref.entryValues.orEmpty().map { JsonPrimitive(it.toString()) }))
                put("value", JsonArray(pref.values.orEmpty().sorted().map { JsonPrimitive(it) }))
            }
            else -> Unit
        }
    }
}

/**
 * Validates [rawValue] against [preference], invokes its `OnPreferenceChangeListener`, and updates
 * and persists the value only when the listener returns `true`.
 */
internal fun applyPreferenceValue(
    preference: Preference,
    rawValue: JsonElement?,
): Boolean {
    if (rawValue == null || rawValue is JsonNull) {
        throw BridgeException.invalid("value", "is required")
    }
    val typedValue: Any =
        when (preference) {
            is TwoStatePreference -> {
                (rawValue as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
                    ?: throw BridgeException.invalid("value", "must be true or false")
            }
            is EditTextPreference, is ListPreference -> {
                (rawValue as? JsonPrimitive)?.takeIf { it.isString }?.content
                    ?: throw BridgeException.invalid("value", "must be a string")
            }
            is MultiSelectListPreference -> {
                val array = rawValue as? JsonArray ?: throw BridgeException.invalid("value", "must be an array of strings")
                array.mapIndexed { index, element ->
                    (element as? JsonPrimitive)?.takeIf { it.isString }?.content
                        ?: throw BridgeException.invalid("value", "element $index must be a string")
                }.toSet()
            }
            else -> throw BridgeException.invalid("key", "does not name an editable preference")
        }

    val accepted = inExtension { preference.callChangeListener(typedValue) }
    if (accepted) {
        @Suppress("UNCHECKED_CAST")
        when (preference) {
            is TwoStatePreference -> preference.isChecked = typedValue as Boolean
            is EditTextPreference -> preference.text = typedValue as String
            is ListPreference -> preference.value = typedValue as String
            is MultiSelectListPreference -> preference.values = typedValue as Set<String>
        }
    }
    return accepted
}
