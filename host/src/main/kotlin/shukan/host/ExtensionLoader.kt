// SPDX-License-Identifier: MPL-2.0
package shukan.host

import com.android.apksig.internal.apk.AndroidBinXmlParser
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import java.io.File
import java.io.OutputStream
import java.net.URLClassLoader
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.cert.Certificate
import java.util.HexFormat
import java.util.jar.JarFile
import javax.xml.XMLConstants
import javax.xml.parsers.DocumentBuilderFactory

/** What an extension's `AndroidManifest.xml` says about it. */
data class ExtensionInfo(
    val packageName: String,
    val versionName: String,
    /** The manifest's `android:versionCode`, if it has one. */
    val versionCode: Int?,
    val entryClass: String,
    val nsfw: Boolean,
    val extensionLib: String?,
    /** SHA-256 of the signer's certificate, as 64 lowercase hex digits; null if the jar is unsigned. */
    val signingKey: String?,
)

class LoadedExtension(
    val info: ExtensionInfo,
    val sources: List<Source>,
    /** The class loader holding the extension's classes. Closing it breaks calls that are still running. */
    val loader: URLClassLoader? = null,
)

/**
 * Loads a Mihon extension from a published or locally converted jar.
 */
object ExtensionLoader {
    /**
     * Reads the manifest and checks the whole jar against its signature. Runs no extension code.
     * Throws [IllegalStateException] if the jar is damaged or altered, or its signature does not
     * cover it all.
     */
    fun readInfo(jar: File): ExtensionInfo {
        val (manifestBytes, signingKey) =
            try {
                JarFile(jar, true).use { file ->
                    val entry = file.getJarEntry("AndroidManifest.xml") ?: error("${jar.name} has no AndroidManifest.xml")
                    file.getInputStream(entry).use { it.readBytes() } to signingKey(file, jar.name)
                }
            } catch (e: SecurityException) {
                // JarFile throws this when an entry's contents do not match its signed digest.
                error("${jar.name} does not match its signature: ${e.message}")
            }
        return if (manifestBytes.size >= 2 && manifestBytes[0] == 3.toByte() && manifestBytes[1] == 0.toByte()) {
            try {
                readBinaryManifest(manifestBytes, signingKey)
            } catch (e: AndroidBinXmlParser.XmlParserException) {
                throw IllegalStateException("The manifest of ${jar.name} is not readable: ${e.message}", e)
            }
        } else {
            readTextManifest(manifestBytes, signingKey, jar.name)
        }
    }

    private fun readTextManifest(manifestBytes: ByteArray, signingKey: String?, name: String): ExtensionInfo {
        val elements =
            PlainXml.elements(manifestBytes) ?: try {
                parseXml(manifestBytes)
            } catch (e: Exception) {
                error("The manifest of $name is not readable: ${e.message}")
            }
        val root = elements.first().attributes
        val meta = HashMap<String, String>()
        for (element in elements) {
            if (element.name == "meta-data") {
                meta[element.attributes["android:name"].orEmpty()] = element.attributes["android:value"].orEmpty()
            }
        }
        return manifestInfo(
            root["package"].orEmpty(), root["android:versionName"].orEmpty(),
            root["android:versionCode"]?.toIntOrNull(), meta, signingKey,
        )
    }

    /** The elements in the order they start, the root first. */
    internal fun parseXml(bytes: ByteArray): List<PlainXml.Element> {
        // The manifest comes from a downloaded file: no DTDs and no external entities.
        val factory =
            DocumentBuilderFactory.newInstance().apply {
                setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
                setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true)
                isNamespaceAware = false
            }
        val nodes = factory.newDocumentBuilder().parse(bytes.inputStream()).getElementsByTagName("*")
        return List(nodes.length) { i ->
            val attributes = nodes.item(i).attributes
            PlainXml.Element(nodes.item(i).nodeName, (0 until attributes.length).associate { attributes.item(it).nodeName to attributes.item(it).nodeValue })
        }
    }

    private val EXTENSION_METADATA = setOf("tachiyomi.extension.class", "tachiyomi.extension.nsfw", "tachiyomix.extensionLib")

    internal fun readBinaryManifest(bytes: ByteArray, signingKey: String?): ExtensionInfo {
        val parser = AndroidBinXmlParser(ByteBuffer.wrap(bytes))
        val android = "http://schemas.android.com/apk/res/android"
        var packageName = ""
        var versionCode: Int? = null
        var versionName = ""
        var inApplication = false
        val meta = HashMap<String, String>()
        while (true) {
            when (parser.next()) {
                AndroidBinXmlParser.EVENT_END_DOCUMENT -> break
                AndroidBinXmlParser.EVENT_END_ELEMENT -> if (parser.depth == 2) inApplication = false
                AndroidBinXmlParser.EVENT_START_ELEMENT -> {
                    when {
                        parser.depth == 1 && parser.name == "manifest" -> {
                            packageName = parser.attribute("", "package").orEmpty()
                            versionCode = parser.attribute(android, "versionCode")?.toIntOrNull()
                            versionName = parser.attribute(android, "versionName").orEmpty()
                        }
                        parser.depth == 2 -> inApplication = parser.name == "application"
                        parser.depth == 3 && inApplication && parser.name == "meta-data" -> {
                            val name = parser.attribute(android, "name")
                            if (name in EXTENSION_METADATA) {
                                val value = parser.attribute(android, "value")
                                if (value != null) meta[checkNotNull(name)] = value
                            }
                        }
                    }
                }
            }
        }
        return manifestInfo(packageName, versionName, versionCode, meta, signingKey)
    }

    private fun AndroidBinXmlParser.attribute(namespace: String, name: String): String? {
        for (i in 0 until attributeCount) {
            if (getAttributeName(i) == name && getAttributeNamespace(i).orEmpty() == namespace) {
                if (getAttributeValueType(i) != AndroidBinXmlParser.VALUE_TYPE_UNSUPPORTED) {
                    return getAttributeStringValue(i)
                }
                // AAPT can type optional metadata, such as the library version, as a float.
                return null
            }
        }
        return null
    }

    private fun manifestInfo(
        packageName: String,
        versionName: String,
        versionCode: Int?,
        meta: Map<String, String>,
        signingKey: String?,
    ): ExtensionInfo {
        val entryClass = meta["tachiyomi.extension.class"]
        check(packageName.isNotBlank() && !entryClass.isNullOrBlank()) { "The manifest names no extension class or package." }
        return ExtensionInfo(
            packageName = packageName,
            versionName = versionName,
            versionCode = versionCode,
            entryClass = if (entryClass.startsWith(".")) packageName + entryClass else entryClass,
            nsfw = meta["tachiyomi.extension.nsfw"] in setOf("1", "true"),
            extensionLib = meta["tachiyomix.extensionLib"],
            signingKey = signingKey,
        )
    }

    internal fun fingerprint(certificate: Certificate): String =
        HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(certificate.encoded))

    /**
     * The one key every entry is signed with, or null if no entry is signed. Reading an entry to
     * the end is what makes [JarFile] check it, and only then are its signers known.
     */
    private fun signingKey(
        file: JarFile,
        name: String,
    ): String? {
        val keys = HashSet<String>()
        val unsigned = ArrayList<String>()
        for (entry in file.entries()) {
            file.getInputStream(entry).use { it.transferTo(OutputStream.nullOutputStream()) }
            if (entry.isDirectory || isSignatureFile(entry.name)) continue
            val signers = entry.codeSigners
            if (signers == null) {
                unsigned += entry.name
                continue
            }
            for (signer in signers) {
                keys += fingerprint(signer.signerCertPath.certificates.first())
            }
        }
        if (keys.isEmpty()) return null
        check(unsigned.isEmpty()) { "$name has entries its signature does not cover: ${unsigned.take(5).joinToString()}" }
        check(keys.size == 1) { "$name is signed by ${keys.size} different keys" }
        return keys.single()
    }

    /** The files that hold a jar's signature, as JarFile itself tells them apart (they sign the others). */
    internal fun isSignatureFile(name: String): Boolean {
        val upper = name.uppercase()
        if (!upper.startsWith("META-INF/") || upper.indexOf('/', 9) >= 0) return false
        return upper == "META-INF/MANIFEST.MF" || upper.startsWith("META-INF/SIG-") ||
            listOf(".SF", ".RSA", ".DSA", ".EC").any { upper.endsWith(it) }
    }

    fun load(
        jar: File,
        info: ExtensionInfo = readInfo(jar),
    ): LoadedExtension {
        val loader = URLClassLoader(arrayOf(jar.toURI().toURL()), ExtensionLoader::class.java.classLoader)
        val instance = Class.forName(info.entryClass, true, loader).getDeclaredConstructor().newInstance()
        val sources =
            when (instance) {
                is SourceFactory -> instance.createSources()
                is Source -> listOf(instance)
                else -> error("${info.entryClass} is neither a Source nor a SourceFactory")
            }
        return LoadedExtension(info, sources, loader)
    }
}
