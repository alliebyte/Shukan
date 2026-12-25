// SPDX-License-Identifier: MPL-2.0
package shukan.host.shims

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.json.JSONStringer
import org.json.JSONTokener
import kotlin.system.exitProcess

/*
 * Tests of the org.json stand-in (src/main/java/org/json), as a plain program like
 * ShimTests.kt:
 *
 *     JsonTestsKt
 *
 * Exit code 0 means every check passed.
 */

private var failures = 0
private var checks = 0

private fun check(name: String, ok: Boolean, detail: () -> String = { "" }) {
    checks++
    if (ok) {
        println("  ok    $name")
    } else {
        failures++
        println("  FAIL  $name\n${detail().prependIndent("        ")}")
    }
}

private fun checkThrows(name: String, type: Class<out Throwable>, block: () -> Unit) {
    val thrown = try {
        block()
        null
    } catch (e: Throwable) {
        e
    }
    check(name, thrown != null && type.isInstance(thrown)) { "threw $thrown" }
}

private fun keyList(o: JSONObject): List<String> {
    val result = mutableListOf<String>()
    val it = o.keys()
    while (it.hasNext()) result.add(it.next())
    return result
}

fun main() {
    println("org.json round trips")
    check(
        "simple object round trip",
        JSONObject("""{"a":1,"b":"x","c":true}""").toString() == """{"a":1,"b":"x","c":true}""",
    )
    check(
        "spaced input canonicalizes",
        JSONObject("{ \"a\" : [ 1 , 2 ] }").toString() == """{"a":[1,2]}""",
    )
    val nested = JSONObject("""{"a":[1,2.5,true,null,"x"],"b":{"c":5.0}}""")
    check(
        "nested round trip, 5.0 prints as 5",
        nested.toString() == """{"a":[1,2.5,true,null,"x"],"b":{"c":5}}""",
    ) { nested.toString() }
    check("nested getInt through objects", nested.getJSONObject("b").getInt("c") == 5)
    check(
        "deeply nested arrays",
        JSONArray("[[1],[2,[3]]]").getJSONArray(1).getJSONArray(1).getInt(0) == 3,
    )
    check(
        "array of objects round trip",
        JSONArray("""[{"k":[true,false,null]}]""").toString() == """[{"k":[true,false,null]}]""",
    )
    check(
        "empty object and array parse",
        JSONObject("{}").length() == 0 && JSONArray("[]").length() == 0,
    )
    check(
        "duplicate keys overwrite",
        JSONObject("""{"a":1,"a":2}""").length() == 1 && JSONObject("""{"a":1,"a":2}""").getInt("a") == 2,
    )

    println("org.json numbers")
    check("integer stays Integer", JSONArray("[42]").get(0) is Int && JSONArray("[42]").getInt(0) == 42)
    check(
        "int overflow becomes Long",
        JSONArray("[2147483648]").get(0) is Long && JSONArray("[2147483648]").getLong(0) == 2147483648L,
    )
    check("double value", JSONArray("[2.5]").getDouble(0) == 2.5)
    check("5.0 serializes as 5", JSONObject().put("k", 5.0).toString() == "{\"k\":5}")
    check("-0.0 serializes as -0", JSONObject().put("k", -0.0).toString() == "{\"k\":-0}")
    check(
        "other numbers keep their own text",
        JSONObject().put("f", 0.1f).put("d", java.math.BigDecimal("1.230")).toString() == """{"f":0.1,"d":1.230}""",
    )
    check("1e300 serializes in exponent form", JSONObject().put("k", 1e300).toString() == "{\"k\":1.0E300}")
    check("hex number 0x10 is 16", JSONArray("[0x10]").getInt(0) == 16)
    check("octal-style 010 is 8", JSONArray("[010]").getInt(0) == 8)
    check("exponent number 1e3 is 1000.0", JSONArray("[1e3]").getDouble(0) == 1000.0)
    check(
        "numberToString basics",
        JSONObject.numberToString(5.0) == "5" && JSONObject.numberToString(5) == "5"
            && JSONObject.numberToString(5.5) == "5.5" && JSONObject.numberToString(2147483648L) == "2147483648",
    )

    println("org.json quoting")
    check("quote plain", JSONObject.quote("abc") == "\"abc\"")
    check("quote quote and backslash", JSONObject.quote("a\"b\\c") == "\"a\\\"b\\\\c\"")
    check("quote escapes slash", JSONObject.quote("a/b") == "\"a\\/b\"") { JSONObject.quote("a/b") }
    check("quote newline and tab", JSONObject.quote("a\nb\tc") == "\"a\\nb\\tc\"")
    check("quote control char", JSONObject.quote("\u0001") == "\"\\u0001\"") { JSONObject.quote("\u0001") }
    check("quote keeps U+2028 raw", JSONObject.quote("a\u2028b") == "\"a\u2028b\"")
    check("quote keeps emoji raw", JSONObject.quote("😀") == "\"😀\"" && JSONObject.quote("😀").length == 4)
    val tricky = "a/b\"c\\d\ne"
    check(
        "serialization escapes via quote",
        JSONObject().put("k", tricky).toString() == "{\"k\":" + JSONObject.quote(tricky) + "}",
    ) { JSONObject().put("k", tricky).toString() }
    check(
        "quote round trip through parser",
        JSONObject("{\"k\":" + JSONObject.quote(tricky) + "}").getString("k") == tricky,
    )

    println("org.json lenient parsing")
    check(
        "unquoted names and values",
        JSONObject("{a: 1, b: two}").getInt("a") == 1 && JSONObject("{a: 1, b: two}").getString("b") == "two",
    )
    check("single-quoted strings", JSONObject("{'a': 'x y'}").getString("a") == "x y")
    check("equals separator", JSONObject("{a=1}").getInt("a") == 1)
    check("arrow separator", JSONObject("{a=>1}").getInt("a") == 1)
    check("semicolon separator in object", JSONObject("{a:1;b:2}").getInt("b") == 2)
    check("semicolon separator in array", JSONArray("[1;2]").getInt(1) == 2)
    check(
        "block and line comments",
        JSONObject("/* lead */ { // line\n a: 1, /* mid */ b: 2 }").getInt("b") == 2,
    )
    check("hash comment", JSONObject("{ # hash\n a: 1 }").getInt("a") == 1)
    check(
        "case-insensitive literals",
        JSONArray("[TRUE, False, NULL]").get(0) == true && JSONArray("[TRUE, False, NULL]").get(1) == false
            && JSONArray("[TRUE, False, NULL]").get(2) === JSONObject.NULL,
    )
    checkThrows("unquoted value with spaces throws", JSONException::class.java) { JSONObject("{a: hello world}") }
    checkThrows("trailing comma in an object throws", JSONException::class.java) { JSONObject("""{"a":1,}""") }
    val gaps = JSONArray("[1,,2,]")
    check("a missing array value is null", gaps.length() == 4 && gaps.isNull(1) && gaps.isNull(3) && gaps.toString() == "[1,null,2,null]") { "$gaps" }
    check("comment right after a value", JSONObject("{a: 1/* one */, b: true // yes\n}").toString() == """{"a":1,"b":true}""")
    check("a byte order mark is skipped", JSONObject("\uFEFF{a: 1}").getInt("a") == 1)

    println("org.json coercions")
    val mixed = JSONObject("""{"n":5,"b":true,"x":null,"o":{"a":1}}""")
    check(
        "getString converts other values",
        listOf("n", "b", "x", "o").map(mixed::getString) == listOf("5", "true", "null", """{"a":1}""") && JSONArray("[7]").getString(0) == "7",
    )
    check("getInt on string", JSONObject("""{"n":"12"}""").getInt("n") == 12)
    val coerced = JSONObject("""{"i":"12","d":"1.5","b":"true"}""")
    check(
        "getLong, getDouble, getBoolean on strings",
        coerced.getLong("i") == 12L && coerced.getDouble("d") == 1.5 && coerced.getBoolean("b"),
    )
    check("getInt truncates a double", JSONObject("""{"x":3.9}""").getInt("x") == 3)
    val optValues = JSONObject("""{"n":5,"t":true}""")
    check(
        "optString coerces and defaults",
        optValues.optString("n") == "5" && optValues.optString("t") == "true"
            && optValues.optString("missing") == "" && optValues.optString("missing", "fb") == "fb",
    )
    check(
        "opt numeric and boolean defaults",
        optValues.optInt("missing") == 0 && optValues.optInt("missing", 7) == 7
            && optValues.optLong("missing") == 0L && optValues.optDouble("missing").isNaN()
            && !optValues.optBoolean("missing") && optValues.optBoolean("missing", true),
    )
    check(
        "opt falls back on wrong type",
        JSONObject("""{"s":"abc"}""").optInt("s", 7) == 7 && JSONObject("""{"s":"abc"}""").optBoolean("s", true),
    )
    check(
        "optJSONArray and optJSONObject type checks",
        JSONObject("""{"a":1}""").optJSONArray("a") == null && JSONObject("""{"a":1}""").optJSONObject("a") == null
            && JSONObject("""{"a":[1]}""").optJSONArray("a") != null,
    )
    check(
        "optString of an object value is its JSON",
        JSONObject("""{"o":{"a":1}}""").optString("o") == "{\"a\":1}",
    )

    println("org.json NULL")
    check(
        "NULL sentinel behaviour",
        JSONObject.NULL.equals(null) && JSONObject.NULL.equals(JSONObject.NULL)
            && JSONObject.NULL.toString() == "null" && !JSONObject.NULL.equals("null"),
    )
    val withNull = JSONObject("""{"x":null}""")
    check(
        "isNull, has and opt for a null value",
        withNull.isNull("x") && withNull.has("x") && withNull.opt("x") === JSONObject.NULL
            && withNull.isNull("missing"),
    )
    check("optString of a null value is \"null\"", withNull.optString("x") == "null")
    val removed = JSONObject()
    removed.put("k", 1)
    removed.put("k", null)
    check("put with null removes the key", !removed.has("k") && removed.length() == 0)

    println("org.json keys")
    val ordered = JSONObject()
    ordered.put("b", 1)
    ordered.put("a", 2)
    ordered.put("c", 3)
    check("keys() keeps insertion order", keyList(ordered) == listOf("b", "a", "c"))
    check("keys() keeps parse order", keyList(JSONObject("""{"z":1,"a":2}""")) == listOf("z", "a"))
    check(
        "names() lists the keys",
        JSONObject("""{"a":1,"b":2}""").names()!!.getString(0) == "a"
            && JSONObject("""{"a":1,"b":2}""").names()!!.getString(1) == "b",
    )
    check("names() of an empty object is null", JSONObject().names() == null)

    println("org.json object and array operations")
    val removable = JSONObject("""{"a":1}""")
    val removedNumber: Any? = removable.remove("a")
    check("remove returns the old value and drops the key", removedNumber == 1 && !removable.has("a") && removable.remove("a") == null)
    check(
        "remove has the signature Android's has",
        JSONObject::class.java.getMethod("remove", String::class.java).returnType == Any::class.java,
    )
    val putOptObj = JSONObject()
    putOptObj.putOpt("k", null)
    val putOptBefore = !putOptObj.has("k")
    putOptObj.putOpt("k", 3)
    check("putOpt ignores null and stores values", putOptBefore && putOptObj.getInt("k") == 3)
    val accumulated = JSONObject()
    accumulated.accumulate("k", 1)
    val accumulatedScalar = accumulated.getInt("k") == 1
    accumulated.accumulate("k", 2)
    check(
        "accumulate scalar then array",
        accumulatedScalar && accumulated.optJSONArray("k")!!.getInt(0) == 1
            && accumulated.optJSONArray("k")!!.getInt(1) == 2,
    )
    val appended = JSONObject()
    appended.append("k", 1)
    appended.append("k", 2)
    check(
        "append builds an array",
        appended.optJSONArray("k")!!.length() == 2 && appended.optJSONArray("k")!!.getInt(1) == 2,
    )
    val copied = JSONObject(JSONObject("""{"a":1,"b":2}"""), arrayOf("a"))
    check("copy constructor takes the listed names", copied.getInt("a") == 1 && !copied.has("b"))
    check("Map constructor keeps null", JSONObject(mapOf("a" to null)).toString() == """{"a":null}""")
    val list = listOf("x", "y")
    check(
        "put keeps the object it is given",
        JSONObject().put("l", list).get("l") === list && JSONObject().put("l", list).toString() == """{"l":"[x, y]"}""",
    )
    check(
        "Map constructor",
        JSONObject(mapOf("a" to 1, "b" to "x")).getInt("a") == 1
            && JSONObject(mapOf("a" to 1, "b" to "x")).getString("b") == "x",
    )
    check(
        "array appends serialize compactly",
        JSONArray().put(1).put("x").put(true).put(2.5).toString() == """[1,"x",true,2.5]""",
    )
    val padded = JSONArray().put(1)
    padded.put(3, "x")
    check(
        "indexed put pads with nulls",
        padded.length() == 4 && padded.isNull(1) && padded.isNull(2)
            && padded.toString() == "[1,null,null,\"x\"]",
    ) { padded.toString() }
    val shrinkable = JSONArray("[1,2,3]")
    val removedValue = shrinkable.remove(0)
    check(
        "remove returns the removed value",
        removedValue == 1 && shrinkable.length() == 2 && shrinkable.getInt(0) == 2,
    )
    check("remove beyond the end returns null", shrinkable.remove(9) == null)
    check("join numbers", JSONArray("[1,2,3]").join("-") == "1-2-3")
    check("join strings", JSONArray("""["a","b"]""").join(",") == "\"a\",\"b\"")
    check(
        "JSONArray toJSONObject",
        JSONArray("[1,2]").toJSONObject(JSONArray("""["a","b"]""")).toString() == "{\"a\":1,\"b\":2}",
    )
    check(
        "JSONObject toJSONArray",
        JSONObject("""{"a":1,"b":2}""").toJSONArray(JSONArray("""["b","a","c"]""")).toString() == "[2,1,null]",
    )
    check(
        "JSONArray equals and hashCode follow the elements",
        JSONArray("[1,2]") == JSONArray("[1,2]")
            && JSONArray("[1,2]").hashCode() == JSONArray("[1,2]").hashCode()
            && JSONArray("[1,2]") != JSONArray("[2,1]")
            && JSONArray("[1,2]") != JSONArray("[1,2.0]"),
    )
    check("array constructor from a primitive array", JSONArray(intArrayOf(4, 5)).toString() == "[4,5]")
    val single = JSONArray("[7]")
    check(
        "opts beyond the end",
        single.optInt(9) == 0 && single.optString(9) == "" && single.opt(9) == null
            && single.optJSONArray(9) == null,
    )
    check(
        "Collection constructor",
        JSONArray(listOf(1, "x", true)).toString() == """[1,"x",true]""",
    )

    println("org.json wrap, tokener and stringer")
    check(
        "wrap converts values",
        JSONObject.wrap(null) === JSONObject.NULL && JSONObject.wrap(5) == 5
            && JSONObject.wrap("s") == "s" && JSONObject.wrap(mapOf("a" to 1)) is JSONObject
            && JSONObject.wrap(listOf(1)) is JSONArray && JSONObject.wrap(intArrayOf(1)) is JSONArray,
    )
    check("tokener nextValue number", JSONTokener("123,").nextValue() == 123)
    check("tokener nextValue string", JSONTokener("\"hi\"").nextValue() == "hi")
    check(
        "tokener nextValue takes a lone word",
        JSONTokener("null").nextValue() === JSONObject.NULL && JSONTokener("true").nextValue() == true && JSONTokener("12").nextValue() == 12,
    )
    check("tokener more()", JSONTokener("  ").more() && !JSONTokener("").more())
    check("tokener next() at the end", JSONTokener("").next() == '\u0000' && JSONTokener(" ").nextClean() == '\u0000')
    check("tokener skipTo returns the character", JSONTokener("ab").run { skipTo('b') == 'b' && next() == 'b' && skipTo('b') == '\u0000' })
    check("dehexchar", JSONTokener.dehexchar('f') == 15 && JSONTokener.dehexchar('0') == 0 && JSONTokener.dehexchar('g') == -1)
    check(
        "JSONStringer object",
        JSONStringer().`object`().key("a").value(1).key("b").value("x").endObject().toString()
            == "{\"a\":1,\"b\":\"x\"}",
    )
    check(
        "JSONStringer array",
        JSONStringer().array().value(true).value(2L).value(2.5).endArray().toString() == "[true,2,2.5]",
    )

    println("org.json pretty printing")
    val pretty = JSONObject("""{"a":1,"b":[1,2],"c":{},"d":[]}""").toString(2)
    val expectedPretty = listOf(
        "{",
        "  \"a\": 1,",
        "  \"b\": [",
        "    1,",
        "    2",
        "  ],",
        "  \"c\": {},",
        "  \"d\": []",
        "}",
    ).joinToString("\n")
    check("toString(2) exact object output", pretty == expectedPretty) { pretty }
    check("toString(2) of empty structures", JSONObject().toString(2) == "{}" && JSONArray().toString(2) == "[]")
    val prettyArray = JSONArray("[1,[2]]").toString(2)
    val expectedPrettyArray = listOf(
        "[",
        "  1,",
        "  [",
        "    2",
        "  ]",
        "]",
    ).joinToString("\n")
    check("toString(2) exact array output", prettyArray == expectedPrettyArray) { prettyArray }

    println("org.json failures")
    checkThrows("unterminated object throws", JSONException::class.java) { JSONObject("{") }
    checkThrows("array text as object throws", JSONException::class.java) { JSONObject("[1,2]") }
    checkThrows("object text as array throws", JSONException::class.java) { JSONArray("""{"a":1}""") }
    checkThrows("missing colon throws", JSONException::class.java) { JSONObject("""{"a" 1}""") }
    checkThrows("unterminated string throws", JSONException::class.java) { JSONObject("""{"a":"unterminated}""") }
    checkThrows("unterminated array throws", JSONException::class.java) { JSONArray("[1,2") }
    checkThrows("bad hex escape throws", JSONException::class.java) { JSONObject("""{"a":"\u00ZZ"}""") }
    checkThrows("numeric name throws", JSONException::class.java) { JSONObject("{1: 2}") }
    checkThrows("getInt of a missing name throws", JSONException::class.java) { JSONObject("{}").getInt("x") }
    checkThrows("getString of a missing name throws", JSONException::class.java) { JSONObject("{}").getString("x") }
    checkThrows("getJSONArray of a number throws", JSONException::class.java) {
        JSONObject("""{"n":5}""").getJSONArray("n")
    }
    checkThrows("put NaN throws", JSONException::class.java) { JSONObject().put("k", Double.NaN) }
    checkThrows("put infinity throws", JSONException::class.java) { JSONObject().put("k", Double.POSITIVE_INFINITY) }
    checkThrows("put with a null name throws", JSONException::class.java) { JSONObject().put(null, "x") }
    checkThrows("array put NaN throws", JSONException::class.java) { JSONArray().put(Double.NaN) }
    checkThrows("array get beyond the end throws", JSONException::class.java) { JSONArray("[1]").get(5) }
    checkThrows("array put at a negative index throws", IndexOutOfBoundsException::class.java) { JSONArray().put(-1, 1) }

    println()
    val summary = if (failures == 0) "ALL OK ($checks checks)" else "$failures of $checks checks FAILED"
    println(summary)
    if (failures != 0) exitProcess(1)
}
