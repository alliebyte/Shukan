// SPDX-License-Identifier: MPL-2.0
package shukan.host.shims

import shukan.host.ExtensionLoader
import shukan.host.PlainXml
import kotlin.random.Random
import kotlin.system.exitProcess

/*
 * Tests of PlainXml, as a plain program like ShimTests.kt: whatever it reads itself must be exactly
 * what the JDK's parser reads, so nothing that parser refuses may get through.
 */

private val MANIFEST = """
<?xml version="1.0" encoding="utf-8"?>
<!-- Made by a tool — do not edit. -->
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="example.invented"
    android:versionCode="12"
    android:versionName="1.4.12" >

    <uses-sdk android:minSdkVersion="26" />
    <application android:label="Reader: 'Invented' >" >
        some text
        <meta-data
            android:name="tachiyomi.extension.class"
            android:value=".Invented" />
        <meta-data android:name="tachiyomi.extension.nsfw" android:value="0"></meta-data>
    </application>
</manifest>
""".trim()

/** Files with something PlainXml has to leave to the JDK's parser, or that are wrong. */
private val OTHERS = listOf(
    "", " ", "<a>", "</a>", "<a/><b/>", "<a/>text", "text<a/>", "<a></b>", "<a><b></a></b>", " <?xml version=\"1.0\"?><a/>",
    "<!DOCTYPE a><a/>", "<!DOCTYPE a [<!ENTITY e SYSTEM \"file:///etc/hosts\">]><a>&e;</a>", "<a b=\"&lt;\"/>", "<a>&amp;</a>",
    "<a b='1'/>", "<a b=\"1\" b=\"2\"/>", "<a b=\"1\"c=\"2\"/>", "<a b=\"<\"/>", "<a b=1/>", "<a b/>", "< a/>", "<a / >", "<a><![CDATA[x]]></a>",
    "<a>]]></a>", "<a><?pi x?></a>", "<a><!-- -- --></a>", "<a><!-- x ---></a>", "<a><!--></a>", "<a>\u0001</a>", "<a b=\"\t\"/>", "<a>\r\n</a>",
    "\uFEFF<a/>", "<a b=\"é\"/>", "<é/>", "<1a/>", "<a b=\"x", "<a", "<", "<a ", "<a b", "<a b=", "<?xml version=\"1.1\"?><a/>",
    "<?xml version=\"1.0\" encoding=\"utf-16\"?><a/>", "<${"n".repeat(1500)}/>", "<a>".repeat(40) + "</a>".repeat(40),
)

private fun describe(elements: List<PlainXml.Element>) = elements.joinToString("\n") { "${it.name} ${it.attributes.toSortedMap()}" }

private fun jdk(bytes: ByteArray) = runCatching { describe(ExtensionLoader.parseXml(bytes)) }.getOrNull()

fun main() {
    var failures = 0
    var plain = 0
    var checks = 0

    fun compare(bytes: ByteArray) {
        val ours = PlainXml.elements(bytes)?.let(::describe) ?: return
        plain++
        val theirs = jdk(bytes)
        if (ours != theirs) {
            failures++
            println("  FAIL  read differently: ${String(bytes)}\n        plain: $ours\n        JDK:   $theirs")
        }
    }

    fun check(name: String, ok: Boolean) {
        checks++
        if (!ok) failures++
        println(if (ok) "  ok    $name" else "  FAIL  $name")
    }

    // The JDK's parser prints a line for each mistake it finds.
    val errors = System.err
    System.setErr(java.io.PrintStream(java.io.OutputStream.nullOutputStream()))
    val manifest = MANIFEST.toByteArray()
    check("an ordinary manifest needs no other parser", PlainXml.elements(manifest)?.size == 5)
    compare(manifest)
    check("everything unusual is left to the JDK's parser", OTHERS.all { PlainXml.elements(it.toByteArray()) == null })
    check("so is a file that is not UTF-8", PlainXml.elements("<a><!--".toByteArray() + 0xE9.toByte() + "--></a>".toByteArray()) == null)

    val random = Random(20261225)
    val pieces = listOf("<", ">", "/", "\"", "=", " ", "&", "-", "--", "]", "]]>", "!", "?", "<a>", "</a>", "<b/>", "<!-- c -->", "\t", "\r", "\n", "'", ":", "x", "é", "\u0000", "a=\"1\"")
    repeat(4000) {
        val text = StringBuilder(MANIFEST)
        repeat(1 + random.nextInt(3)) {
            val at = random.nextInt(text.length)
            when (random.nextInt(3)) {
                0 -> text.insert(at, pieces.random(random))
                1 -> text.deleteRange(at, minOf(text.length, at + 1 + random.nextInt(4)))
                else -> text.replace(at, at + 1, pieces.random(random))
            }
        }
        compare(text.toString().toByteArray())
    }
    System.setErr(errors)
    check("$plain of 4001 changed manifests were read, all as the JDK's parser reads them", failures == 0 && plain > 500)
    println(if (failures == 0) "ALL OK ($checks checks)" else "$failures FAILED")
    exitProcess(if (failures == 0) 0 else 1)
}
