// SPDX-License-Identifier: MPL-2.0
package shukan.host.contract

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import shukan.host.Bridge
import shukan.host.ExtensionApk
import shukan.host.ExtensionLoader
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes

internal fun checkApkConversion(published: File) {
    val folder = Files.createTempDirectory("shukan-apk-test").toFile()
    try {
        val cache = File(folder, "cache")
        val signedInfo = ExtensionLoader.readInfo(published)
        val key = checkNotNull(signedInfo.signingKey)
        val pkg = signedInfo.packageName
        val version = checkNotNull(signedInfo.versionCode)
        fun fixture(scheme: Int) = File(folder, "fixture-v$scheme.apk").apply {
            checkNotNull(TestServer::class.java.getResourceAsStream("/apk/$name")).use { input ->
                outputStream().use { input.copyTo(it) }
            }
        }

        fun call(method: String, args: JsonObject): JsonObject =
            Json.parseToJsonElement(Bridge.call(buildJsonObject {
                put("id", "apk-test")
                put("method", method)
                put("args", args)
            }.toString())).jsonObject

        fun convert(apk: File, output: File, signer: String = key, code: Int = version) =
            call("extension.convertApk", buildJsonObject {
                put("apk", apk.path)
                put("jar", output.path)
                put("cache", cache.path)
                put("signingKey", signer)
                put("packageName", pkg)
                put("versionCode", code)
            })

        val v1 = fixture(1)
        val v2 = fixture(2)
        val output = File(folder, "test.jar")
        val wrongSigner = convert(v1, output, signer = "0".repeat(64))
        check(wrongSigner["ok"]?.jsonObject?.get("signingKey")?.jsonPrimitive?.content == key) { wrongSigner.toString() }
        val wrongVersion = convert(v2, output, code = version + 1)
        check(wrongVersion["ok"]?.jsonObject?.get("versionCode")?.jsonPrimitive?.content == version.toString()) { wrongVersion.toString() }
        check(!output.exists() && !cache.exists()) { "A different signer or version reached conversion." }

        fun load(jar: File, digest: String?) = call("extension.load", buildJsonObject {
            put("jar", jar.path)
            if (digest != null) put("sha256", digest)
        })
        fun sources(response: JsonObject) = response.getValue("ok").jsonObject.getValue("sources").jsonArray.map {
            it.jsonObject.filterKeys { name -> name != "baseUrl" }
        }
        val publishedSources = sources(load(published, null))
        for (apk in listOf(v1, v2)) {
            val converted = convert(apk, output)
            check("ok" in converted) { converted.toString() }
            check(ExtensionLoader.readInfo(output).copy(signingKey = key, extensionLib = signedInfo.extensionLib) == signedInfo)
            val digest = ExtensionApk.sha256(output)
            val loaded = load(output, digest)
            check("ok" in loaded && sources(loaded) == publishedSources) { loaded.toString() }
            val cacheEntry = File(cache, "${ExtensionApk.sha256(apk)}-$digest.jar")
            val original = Files.readAttributes(cacheEntry.toPath(), BasicFileAttributes::class.java).fileKey()
            Files.delete(output.toPath())
            val abandoned = File(cache, "converted-abandoned.tmp").apply { writeText("interrupted copy") }
            check("ok" in convert(apk, output))
            check(!abandoned.exists()) { "A cache hit left an abandoned conversion file." }
            check(ExtensionApk.sha256(output) == digest)
            check(Files.readAttributes(cacheEntry.toPath(), BasicFileAttributes::class.java).fileKey() == original)
            output.appendBytes(byteArrayOf(0))
            check(load(output, digest)["error"]?.jsonObject?.get("code")?.jsonPrimitive?.content == "extensionInvalid")
            Files.delete(output.toPath())

            val altered = File(folder, "altered.apk")
            apk.copyTo(altered, overwrite = true)
            // Change an authenticated byte while leaving the ZIP directory in place.
            java.io.RandomAccessFile(altered, "rw").use { file ->
                file.seek(100)
                val byte = file.read()
                file.seek(100)
                file.write(byte xor 1)
            }
            val refused = convert(altered, output)
            check(refused["error"]?.jsonObject?.get("code")?.jsonPrimitive?.content == "extensionInvalid")
            check(!output.exists())
        }
        check(cache.listFiles()?.size == 2) { "Different APK bytes must have separate cache entries." }
        call("extension.unload", buildJsonObject { put("packageName", pkg) })
    } finally {
        folder.deleteRecursively()
    }
}
