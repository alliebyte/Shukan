// SPDX-License-Identifier: MPL-2.0
package shukan.bench

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import okhttp3.OkHttpClient
import okhttp3.Request
import okio.buffer
import org.jsoup.Jsoup
import java.io.ByteArrayInputStream
import java.io.File
import java.math.BigInteger
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/** Single kinds of work for tools/java-bench, each called with the folder of its fixtures. */
object Micro {
    private val megabyte = ByteArray(1 shl 20) { (it * 31 + (it shr 7)).toByte() }
    private val key = SecretKeySpec(ByteArray(16) { it.toByte() }, "AES")

    @JvmStatic
    fun set(argument: String): String = System.setProperty(argument.substringBefore('='), argument.substringAfter('=')) ?: ""

    @JvmStatic
    fun sha256(argument: String): String = BigInteger(1, MessageDigest.getInstance("SHA-256").digest(megabyte)).toString(16)

    @JvmStatic
    fun sha1(argument: String): String = BigInteger(1, MessageDigest.getInstance("SHA-1").digest(megabyte)).toString(16)

    @JvmStatic
    fun md5(argument: String): String = BigInteger(1, MessageDigest.getInstance("MD5").digest(megabyte)).toString(16)

    @JvmStatic
    fun hmac(argument: String): String {
        val mac = Mac.getInstance("HmacSHA256").apply { init(key) }
        repeat(200) { mac.update(mac.doFinal("message $it".toByteArray())) }
        return BigInteger(1, mac.doFinal()).toString(16)
    }

    @JvmStatic
    fun aesCbc(argument: String): String {
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.ENCRYPT_MODE, key, IvParameterSpec(ByteArray(16)))
        val encrypted = cipher.doFinal(megabyte)
        cipher.init(Cipher.DECRYPT_MODE, key, IvParameterSpec(ByteArray(16)))
        check(cipher.doFinal(encrypted).contentEquals(megabyte))
        return "ok"
    }

    @JvmStatic
    fun aesGcm(argument: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, ByteArray(12) { System.nanoTime().toByte() }))
        val nonce = cipher.iv
        val encrypted = cipher.doFinal(megabyte)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, nonce))
        check(cipher.doFinal(encrypted).contentEquals(megabyte))
        return "ok"
    }

    @JvmStatic
    fun gzip(argument: String): String {
        val output = java.io.ByteArrayOutputStream()
        GZIPOutputStream(output).use { it.write(megabyte) }
        return GZIPInputStream(ByteArrayInputStream(output.toByteArray())).readBytes().size.toString()
    }

    /** What extensions do that accept Brotli answers (OkHttp's CompressionInterceptor). */
    @JvmStatic
    fun brotli(argument: String): String =
        okhttp3.brotli.Brotli
            .decompress(okio.Buffer().write(File(argument, "list.html.br").readBytes()))
            .buffer()
            .readUtf8()
            .length
            .toString()

    @JvmStatic
    fun chacha(argument: String): String {
        val cipher = Cipher.getInstance("ChaCha20-Poly1305")
        val key = SecretKeySpec(ByteArray(32) { it.toByte() }, "ChaCha20")
        val nonce = IvParameterSpec(ByteArray(12) { System.nanoTime().toByte() })
        cipher.init(Cipher.ENCRYPT_MODE, key, nonce)
        val encrypted = cipher.doFinal(megabyte)
        val decipher = Cipher.getInstance("ChaCha20-Poly1305")
        decipher.init(Cipher.DECRYPT_MODE, key, nonce)
        check(decipher.doFinal(encrypted).contentEquals(megabyte))
        return "ok"
    }

    /** [regex], [jsoup] and [strings] on a page in Japanese. */
    @JvmStatic
    fun wide(argument: String): String {
        val html = File(argument, "list-ja.html").readText()
        val links = Regex("""<a[^>]+href="([^"]+)"[^>]*>\s*([^<]+?)\s*</a>""").findAll(html).count()
        val document = Jsoup.parse(html, "http://127.0.0.1/")
        val counts = HashMap<String, Int>()
        for (word in html.split(' ', '"', '<', '>', '=')) counts.merge(word.trim().lowercase(), 1, Int::plus)
        return "$links ${document.select("h3.title a[href]").size} ${document.text().length} ${counts.size} ${html.replace(Regex("\\s+"), " ").length}"
    }

    @JvmStatic
    fun regex(argument: String): String {
        val html = File(argument, "list.html").readText()
        val links = Regex("""<a[^>]+href="([^"]+)"[^>]*>\s*([^<]+?)\s*</a>""").findAll(html).count()
        return "$links ${html.replace(Regex("\\s+"), " ").length}"
    }

    @JvmStatic
    fun jsoup(argument: String): String {
        val document = Jsoup.parse(File(argument, "list.html").readText(), "http://127.0.0.1/")
        return "${document.select("div.page-listing-item div.manga-item h3.title a[href]").size} ${document.text().length}"
    }

    @JvmStatic
    fun json(argument: String): String {
        val text = File(argument, "search.json").readText()
        val tree = Json.parseToJsonElement(text).jsonObject
        return "${tree["data"]!!.jsonArray.size} ${tree.toString().length} ${org.json.JSONObject(text).getJSONArray("data").length()}"
    }

    @JvmStatic
    fun strings(argument: String): String {
        val counts = HashMap<String, Int>()
        val text = File(argument, "list.html").readText()
        for (word in text.split(' ', '"', '<', '>', '=')) counts.merge(word.trim().lowercase(), 1, Int::plus)
        return counts.entries.sortedByDescending { it.value }.take(3).joinToString() + text.toByteArray().decodeToString().hashCode()
    }

    /**
     * One HTTPS request on a new connection, against the bench server with its own certificate
     * authority: the handshake, the chain check and a small body.
     */
    @JvmStatic
    fun tls(argument: String): String {
        val client = tlsClient(argument)
        val answer = client.newCall(Request.Builder().url("https://localhost:18795/list.html").build()).execute().use { it.body.bytes().size }
        client.connectionPool.evictAll()
        client.dispatcher.executorService.shutdown()
        return "$answer"
    }

    /** One 4 MB download over HTTPS. */
    @JvmStatic
    fun tlsDownload(argument: String): String {
        val client = tlsClient(argument)
        return client.newCall(Request.Builder().url("https://localhost:18795/big.bin").build()).execute().use { it.body.bytes().size }.toString()
    }

    private var trusted: Pair<SSLContext, X509TrustManager>? = null

    private fun tlsClient(folder: String): OkHttpClient {
        val (context, manager) = trusted ?: run {
            val authority = File(folder, "ca.pem").inputStream().use { CertificateFactory.getInstance("X.509").generateCertificate(it) }
            val store = KeyStore.getInstance("PKCS12").apply { load(null); setCertificateEntry("ca", authority) }
            val manager = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
                .apply { init(store) }.trustManagers.first() as X509TrustManager
            (SSLContext.getInstance("TLS").apply { init(null, arrayOf(manager), null) } to manager).also { trusted = it }
        }
        // A new session each time, as for a site not visited before.
        context.clientSessionContext.ids.asSequence().forEach { context.clientSessionContext.getSession(it)?.invalidate() }
        return OkHttpClient.Builder().sslSocketFactory(context.socketFactory, manager)
            .callTimeout(120, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS).connectTimeout(60, TimeUnit.SECONDS).build()
    }

    /** Java heap in use after a collection, and class counts are read from a javacore by run.sh. */
    @JvmStatic
    fun heap(argument: String): String {
        repeat(2) { System.gc() }
        val runtime = Runtime.getRuntime()
        return "used=${(runtime.totalMemory() - runtime.freeMemory()) shr 10}K total=${runtime.totalMemory() shr 10}K"
    }
}
