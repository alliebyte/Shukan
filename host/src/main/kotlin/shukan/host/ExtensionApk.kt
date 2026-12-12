// SPDX-License-Identifier: MPL-2.0
package shukan.host

import com.android.apksig.ApkVerifier
import io.github.kksimp.dex2jvm.DexConverter
import io.github.kksimp.dex2jvm.Options
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.HexFormat
import java.util.jar.JarEntry
import java.util.jar.JarFile
import java.util.jar.JarOutputStream

/** Verifies and converts an extension APK without loading any of its classes. */
internal object ExtensionApk {
    private const val maxApkBytes = 32 * 1024 * 1024
    private const val maxJarBytes = 32 * 1024 * 1024
    private const val maxDexBytes = 8 * 1024 * 1024
    private const val maxClasses = 4096
    private const val maxManifestBytes = 1024 * 1024
    private const val maxEntries = 8192
    private const val manifestName = "AndroidManifest.xml"
    private val dexName = Regex("classes(?:[2-9]|[1-9][0-9]+)?\\.dex")

    /** The VM has a fixed heap. Process one APK at a time, including cache fills. */
    @Synchronized
    fun prepare(
        apk: File,
        jar: File,
        cache: File,
        signingKey: String,
        packageName: String,
        versionCode: Int,
    ): ExtensionInfo {
        check(apk.isFile && apk.length() in 1..maxApkBytes.toLong()) { "The extension APK is missing or too large." }
        JarFile(apk, false).use { archive ->
            check(archive.size() <= maxEntries) { "The extension APK has too many entries." }
            val entries = archive.entries().toList()
            check(entries.map { it.name }.toSet().size == entries.size) { "The extension APK has duplicate entries." }
            var size = 0L
            for (entry in entries) {
                check(entry.size in 0..(maxApkBytes - size)) { "The expanded extension APK is too large." }
                size += entry.size
            }
        }

        val verified = ApkVerifier.Builder(apk).build().verify()
        check(verified.isVerified) {
            "The APK signature could not be verified: ${verified.allErrors.firstOrNull() ?: "missing signature"}"
        }
        val certificate = verified.signerCertificates.singleOrNull()
        check(certificate != null) { "The APK must have one signer." }
        val fingerprint = ExtensionLoader.fingerprint(certificate)

        // For v1, verify the exact bytes returned by the Java ZIP reader too.
        // v2 and newer authenticate the entire ZIP data and its directory.
        val verifyEntries = !verified.isVerifiedUsingV2Scheme && !verified.isVerifiedUsingV3Scheme &&
            !verified.isVerifiedUsingV31Scheme
        JarFile(apk, verifyEntries).use { archive ->
            val manifest = archive.getJarEntry(manifestName) ?: error("The APK has no Android manifest.")
            val manifestBytes = archive.readVerified(manifest, maxManifestBytes, fingerprint, verifyEntries)
            val info = ExtensionLoader.readBinaryManifest(manifestBytes, fingerprint)
            if (info.signingKey != signingKey || info.packageName != packageName || info.versionCode != versionCode) {
                return info
            }

            val digest = sha256(apk)
            if (!copyFromCache(cache, digest, jar)) {
                writeJar(jar, archive, manifestBytes, info, fingerprint, verifyEntries)
                cacheJar(jar, cache, digest)
            }
            return info
        }
    }

    private fun JarFile.readVerified(entry: JarEntry, limit: Int, key: String, verify: Boolean): ByteArray {
        check(entry.size in 0..limit.toLong()) { "${entry.name} is too large." }
        val data = getInputStream(entry).use { it.readNBytes(limit + 1) }
        check(data.size.toLong() == entry.size) { "${entry.name} has an inconsistent size." }
        if (verify) {
            val signer = entry.codeSigners?.singleOrNull()?.signerCertPath?.certificates?.firstOrNull()
            check(signer != null && ExtensionLoader.fingerprint(signer) == key) {
                "${entry.name} is not covered by the APK signer."
            }
        }
        return data
    }

    private fun writeJar(
        jar: File,
        archive: JarFile,
        manifest: ByteArray,
        info: ExtensionInfo,
        key: String,
        verify: Boolean,
    ) {
        val entries = archive.entries().toList()
        val dex = entries.filter { dexName.matches(it.name) }.sortedBy { it.name.length }
        check(dex.any { it.name == "classes.dex" }) { "The extension APK has no classes.dex." }
        check(dex.sumOf { it.size } <= maxDexBytes) { "The extension DEX is too large." }
        // Convert all DEX files in one session so the converter can resolve types across them.
        // Serialise the worker as well as the requests to limit interpreter heap use.
        Options.threads = 1
        val session = DexConverter.open(*dex.map { archive.readVerified(it, maxDexBytes, key, verify) }.toTypedArray())
        val classCount = session.dexFiles().sumOf { it.classes().size }
        check(classCount <= maxClasses) { "The extension defines too many classes." }
        check(session.classNames().size == classCount) { "The extension defines duplicate classes." }
        check(info.entryClass.replace('.', '/') in session.classNames()) {
            "The extension's entry class is missing from its DEX."
        }

        var remaining = maxJarBytes
        JarOutputStream(jar.outputStream().buffered()).use { output ->
            fun write(name: String, bytes: ByteArray) {
                check(bytes.size <= remaining) { "The converted jar is too large." }
                remaining -= bytes.size
                check(name.split('/').none { it.isEmpty() || it == "." || it == ".." } && '\\' !in name) {
                    "Invalid jar entry: $name"
                }
                output.putNextEntry(JarEntry(name))
                output.write(bytes)
                output.closeEntry()
            }
            write(manifestName, manifest)
            session.forEach { name, bytecode -> write("$name.class", bytecode) }
            check(session.errors().isEmpty()) {
                "The extension DEX could not be converted: ${session.errors().entries.first()}"
            }
            for (entry in entries) {
                val name = entry.name
                if (entry.isDirectory || name == manifestName || name.endsWith(".dex") || name.endsWith(".class") ||
                    name.startsWith("lib/") || ExtensionLoader.isSignatureFile(name)
                ) continue
                write(name, archive.readVerified(entry, remaining, key, verify))
            }
        }
    }

    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(16 * 1024)
            var count = input.read(buffer)
            while (count != -1) {
                digest.update(buffer, 0, count)
                count = input.read(buffer)
            }
        }
        return HexFormat.of().formatHex(digest.digest())
    }

    private fun copyFromCache(folder: File, apkDigest: String, jar: File): Boolean {
        val entries = folder.listFiles() ?: return false
        // A process kill can interrupt the atomic cache fill before its finally block runs.
        for (entry in entries) {
            if (entry.name.startsWith("converted-") && entry.extension == "tmp") entry.delete()
        }
        val cached = entries.firstOrNull { it.name.startsWith("$apkDigest-") && it.extension == "jar" }
            ?: return false
        try {
            if (cached.length() in 1..maxJarBytes.toLong() &&
                sha256(cached) == cached.nameWithoutExtension.substringAfter('-')
            ) {
                Files.copy(cached.toPath(), jar.toPath())
                cached.setLastModified(System.currentTimeMillis())
                return true
            }
            cached.delete()
        } catch (_: IOException) {
            Files.deleteIfExists(jar.toPath())
        }
        return false
    }

    private fun cacheJar(jar: File, folder: File, apkDigest: String) {
        try {
            val cached = File(folder, "$apkDigest-${sha256(jar)}.jar")
            Files.createDirectories(folder.toPath())
            val temporary = Files.createTempFile(folder.toPath(), "converted-", ".tmp")
            try {
                Files.copy(jar.toPath(), temporary, StandardCopyOption.REPLACE_EXISTING)
                Files.move(temporary, cached.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } finally {
                Files.deleteIfExists(temporary)
            }
            var bytes = 0L
            val entries = folder.listFiles().orEmpty()
                .filter { it.extension == "jar" }.sortedByDescending { it.lastModified() }
            for ((index, entry) in entries.withIndex()) {
                bytes += entry.length()
                if (index >= 32 || bytes > 64 * 1024 * 1024) entry.delete()
            }
        } catch (_: IOException) {
            // A purge or a full cache must not prevent installing a successfully converted extension.
        }
    }
}
