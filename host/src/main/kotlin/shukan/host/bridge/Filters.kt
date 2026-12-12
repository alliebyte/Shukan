// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import eu.kanade.tachiyomi.source.model.Filter
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/*
 * Filters (docs/bridge-contract.md section 4). A Mihon FilterList is stateful and owned by the
 * extension, so the host never keeps one between calls: the app sends back the whole tree with
 * the states it wants, and they are copied onto a fresh `getFilterList()` by position.
 */

internal fun typeNameOf(filter: Filter<*>): String =
    when (filter) {
        is Filter.Header -> "header"
        is Filter.Separator -> "separator"
        is Filter.Select<*> -> "select"
        is Filter.Text -> "text"
        is Filter.CheckBox -> "checkbox"
        is Filter.TriState -> "tristate"
        is Filter.Group<*> -> "group"
        is Filter.Sort -> "sort"
        else -> "unknown"
    }

internal fun Filter<*>.toJson(): JsonObject =
    buildJsonObject {
        put("type", typeNameOf(this@toJson))
        put("name", name)
        when (val filter = this@toJson) {
            is Filter.Select<*> -> {
                put("values", JsonArray(filter.displayValues.map { JsonPrimitive(it) }))
                put("state", filter.state)
            }
            is Filter.Text -> put("state", filter.state)
            is Filter.CheckBox -> put("state", filter.state)
            is Filter.TriState -> put("state", filter.state)
            is Filter.Group<*> ->
                put(
                    "children",
                    JsonArray(
                        filter.state.map { child ->
                            (child as? Filter<*>)?.toJson() ?: buildJsonObject {
                                put("type", "unknown")
                                put("name", "")
                            }
                        },
                    ),
                )
            is Filter.Sort -> {
                put("values", JsonArray(filter.values.map { JsonPrimitive(it) }))
                val selection = filter.state
                put(
                    "state",
                    if (selection == null) {
                        JsonNull
                    } else {
                        buildJsonObject {
                            put("index", selection.index)
                            put("ascending", selection.ascending)
                        }
                    },
                )
            }
            else -> Unit
        }
    }

/** Copies the states in [source] onto [target]; the two trees must have the same shape. */
internal fun applyFilterStates(
    target: List<Filter<*>>,
    source: JsonArray,
    path: String = "filters",
) {
    if (target.size != source.size) {
        throw BridgeException.invalid(path, "has ${source.size} entries but the source offers ${target.size}")
    }
    target.forEachIndexed { index, filter ->
        val here = "$path[$index]"
        val entry = source[index] as? JsonObject ?: throw BridgeException.invalid(here, "must be an object")
        val type = entry.requireString("type", "$here.type")
        val name = entry.optString("name", "$here.name") ?: ""
        if (type != typeNameOf(filter) || name != filter.name) {
            throw BridgeException.invalid(here, "is a $type \"$name\" but the source's filter here is a ${typeNameOf(filter)} \"${filter.name}\"")
        }
        @Suppress("UNCHECKED_CAST")
        val settable = filter as Filter<Any?>
        when (filter) {
            is Filter.Select<*> -> {
                val chosen = entry.requireInt("state", "$here.state")
                if (chosen !in filter.values.indices) throw BridgeException.invalid("$here.state", "is outside the ${filter.values.size} choices")
                settable.state = chosen
            }
            is Filter.Text -> settable.state = entry.requireString("state", "$here.state")
            is Filter.CheckBox -> settable.state = entry.optBoolean("state", false, "$here.state")
            is Filter.TriState -> {
                val chosen = entry.requireInt("state", "$here.state")
                if (chosen !in 0..2) throw BridgeException.invalid("$here.state", "must be 0, 1 or 2")
                settable.state = chosen
            }
            is Filter.Group<*> -> {
                val children = entry.optArray("children", "$here.children") ?: JsonArray(emptyList())
                val own = (filter.state as List<*>).map { it as? Filter<*> ?: throw BridgeException.invalid(here, "holds a child the host cannot describe") }
                applyFilterStates(own, children, "$here.children")
            }
            is Filter.Sort -> {
                val raw = entry["state"]
                settable.state =
                    when (raw) {
                        null, JsonNull -> null
                        is JsonObject -> {
                            val selected = raw.requireInt("index", "$here.state.index")
                            if (selected !in filter.values.indices) throw BridgeException.invalid("$here.state.index", "is outside the ${filter.values.size} choices")
                            Filter.Sort.Selection(selected, raw.optBoolean("ascending", true, "$here.state.ascending"))
                        }
                        else -> throw BridgeException.invalid("$here.state", "must be null or an object")
                    }
            }
            else -> Unit
        }
    }
}
