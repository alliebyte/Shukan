// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import android.webkit.JavascriptInterface
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method

/**
 * Calls from the page's JavaScript into an object given to `WebView.addJavascriptInterface`. Only public
 * methods annotated `@JavascriptInterface` are callable, as on Android. Calls are one way: WebKit has no
 * way to block the page while Java runs, so the page gets `undefined` back, never the method's result.
 */
object JsInterfaces {
    /** The names of [target]'s callable methods. */
    @JvmStatic
    fun methodNames(target: Any): List<String> = callable(target).map { it.name }.distinct().sorted()

    /** Calls [method] on [target] with the page's [args]; false if no such method takes that many. */
    @JvmStatic
    fun invoke(
        target: Any,
        method: String,
        args: JsonArray,
    ): Boolean {
        val candidate = callable(target).firstOrNull { it.name == method && it.parameterCount == args.size } ?: return false
        val values = Array(args.size) { convert(args[it], candidate.parameterTypes[it]) }
        try {
            // Interfaces are often anonymous or private classes, whose public methods reflection only
            // calls once allowed to.
            candidate.trySetAccessible()
            candidate.invoke(target, *values)
        } catch (e: InvocationTargetException) {
            System.err.println("[web] JavaScript interface ${target.javaClass.name}.$method threw ${e.targetException}")
        } catch (e: IllegalAccessException) {
            System.err.println("[web] JavaScript interface ${target.javaClass.name}.$method cannot be called ($e)")
        } catch (e: IllegalArgumentException) {
            System.err.println("[web] JavaScript interface ${target.javaClass.name}.$method: arguments do not fit ($e)")
        }
        return true
    }

    private fun callable(target: Any): List<Method> = target.javaClass.methods.filter { it.isAnnotationPresent(JavascriptInterface::class.java) }

    /** Android's conversions: JavaScript numbers to Java numbers, anything to a String, missing to defaults. */
    private fun convert(
        value: JsonElement,
        type: Class<*>,
    ): Any? {
        val primitive = value as? JsonPrimitive
        val isNull = value is JsonNull
        val number = primitive?.takeUnless { it.isString }?.doubleOrNull
        return when (type) {
            String::class.java ->
                when {
                    isNull -> null
                    primitive == null -> value.toString()
                    primitive.isString -> primitive.content
                    number != null && number == Math.floor(number) && !number.isInfinite() && Math.abs(number) < 1e15 ->
                        number.toLong().toString()
                    else -> primitive.content
                }
            Int::class.javaPrimitiveType, Int::class.javaObjectType -> number?.toInt() ?: if (type.isPrimitive) 0 else null
            Long::class.javaPrimitiveType, Long::class.javaObjectType -> number?.toLong() ?: if (type.isPrimitive) 0L else null
            Double::class.javaPrimitiveType, Double::class.javaObjectType -> number ?: if (type.isPrimitive) 0.0 else null
            Float::class.javaPrimitiveType, Float::class.javaObjectType -> number?.toFloat() ?: if (type.isPrimitive) 0f else null
            Short::class.javaPrimitiveType, Short::class.javaObjectType -> number?.toInt()?.toShort() ?: if (type.isPrimitive) 0.toShort() else null
            Byte::class.javaPrimitiveType, Byte::class.javaObjectType -> number?.toInt()?.toByte() ?: if (type.isPrimitive) 0.toByte() else null
            Boolean::class.javaPrimitiveType, Boolean::class.javaObjectType ->
                primitive?.takeUnless { it.isString }?.booleanOrNull ?: if (type.isPrimitive) false else null
            else -> null
        }
    }
}
