// SPDX-License-Identifier: MPL-2.0
package shukan.host.bridge

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull

/*
 * Reading request arguments. A missing or wrongly typed required argument is `invalidArguments`
 * and names the argument. `path` is the argument's name as the app sees it, such as "manga.url".
 */

private fun JsonObject.present(name: String): JsonElement? = this[name]?.takeUnless { it is JsonNull }

internal fun JsonObject.requireString(
    name: String,
    path: String = name,
): String {
    val element = present(name) ?: throw BridgeException.invalid(path, "is required")
    val primitive = element as? JsonPrimitive
    if (primitive == null || !primitive.isString) throw BridgeException.invalid(path, "must be a string")
    return primitive.content
}

internal fun JsonObject.optString(
    name: String,
    path: String = name,
): String? {
    val element = present(name) ?: return null
    val primitive = element as? JsonPrimitive
    if (primitive == null || !primitive.isString) throw BridgeException.invalid(path, "must be a string")
    return primitive.content
}

internal fun JsonObject.requireInt(
    name: String,
    path: String = name,
): Int = optInt(name, path) ?: throw BridgeException.invalid(path, "is required")

internal fun JsonObject.optInt(
    name: String,
    path: String = name,
): Int? {
    val element = present(name) ?: return null
    val number = (element as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull
    if (number == null || number < Int.MIN_VALUE || number > Int.MAX_VALUE) throw BridgeException.invalid(path, "must be an integer")
    return number.toInt()
}

internal fun JsonObject.optLong(
    name: String,
    path: String = name,
): Long? {
    val element = present(name) ?: return null
    return (element as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull
        ?: throw BridgeException.invalid(path, "must be an integer")
}

internal fun JsonObject.optDouble(
    name: String,
    path: String = name,
): Double? {
    val element = present(name) ?: return null
    return (element as? JsonPrimitive)?.takeUnless { it.isString }?.doubleOrNull
        ?: throw BridgeException.invalid(path, "must be a number")
}

internal fun JsonObject.optBoolean(
    name: String,
    default: Boolean,
    path: String = name,
): Boolean {
    val element = present(name) ?: return default
    return (element as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
        ?: throw BridgeException.invalid(path, "must be true or false")
}

internal fun JsonObject.requireObject(
    name: String,
    path: String = name,
): JsonObject {
    val element = present(name) ?: throw BridgeException.invalid(path, "is required")
    return element as? JsonObject ?: throw BridgeException.invalid(path, "must be an object")
}

internal fun JsonObject.optObject(
    name: String,
    path: String = name,
): JsonObject? {
    val element = present(name) ?: return null
    return element as? JsonObject ?: throw BridgeException.invalid(path, "must be an object")
}

internal fun JsonObject.optArray(
    name: String,
    path: String = name,
): JsonArray? {
    val element = present(name) ?: return null
    return element as? JsonArray ?: throw BridgeException.invalid(path, "must be an array")
}
