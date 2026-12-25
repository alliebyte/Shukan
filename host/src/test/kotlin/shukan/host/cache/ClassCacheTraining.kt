// SPDX-License-Identifier: MPL-2.0
package shukan.host.cache

import com.sun.net.httpserver.HttpsConfigurator
import com.sun.net.httpserver.HttpsServer
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.security.KeyStore
import java.util.jar.JarFile
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/*
 * Fills the class cache that the app bundles (runtime/56-class-cache.sh) with the classes the contract and
 * shim tests, which run first, do not reach: those of an https connection, and the parts of the host that
 * need a real site. A class that is missing here still works; it only loads more slowly.
 *
 *     ClassCacheTrainingKt <folder of the host's jars> <test-signing.p12>
 */

/** Jars (by the start of their name) and the classes in them (by prefix) worth having whether or not a test uses them. */
private val always =
    mapOf(
        "shukan-host" to listOf(""),
        "okhttp-jvm" to listOf("okhttp3/internal/http2/", "okhttp3/internal/connection/", "okhttp3/internal/tls/", "okhttp3/internal/ws/"),
    )

fun main(args: Array<String>) {
    connect(File(args[1]))
    val loader = OkHttpClient::class.java.classLoader
    var loaded = 0
    for (jar in File(args[0]).listFiles().orEmpty().sorted()) {
        val prefixes = always.entries.firstOrNull { jar.name.startsWith(it.key) }?.value ?: continue
        JarFile(jar).use { file ->
            for (entry in file.entries()) {
                if (!entry.name.endsWith(".class") || prefixes.none { entry.name.startsWith(it) }) continue
                if (entry.name.startsWith("META-INF/")) continue
                // Some stand-ins refer to classes that are not there on purpose; those are not needed either.
                if (runCatching { Class.forName(entry.name.removeSuffix(".class").replace('/', '.'), false, loader) }.isSuccess) loaded++
            }
        }
    }
    println("loaded $loaded classes by name")
    check(loaded > 300) { "only $loaded classes; were the jars moved or renamed?" }
}

/** One https request that works and one that the bundled certificate authorities refuse, both on this machine. */
private fun connect(keyFile: File) {
    val password = "contracttest".toCharArray()
    val keys = KeyStore.getInstance("PKCS12").apply { keyFile.inputStream().use { load(it, password) } }
    val keyManagers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, password) }.keyManagers
    val trusted = KeyStore.getInstance("PKCS12").apply { load(null) }
    trusted.setCertificateEntry("test", keys.getCertificate(keys.aliases().nextElement()))
    val trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(trusted) }.trustManagers
    val context = SSLContext.getInstance("TLS").apply { init(keyManagers, trust, null) }

    val server = HttpsServer.create(InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0)
    server.httpsConfigurator = HttpsConfigurator(context)
    server.createContext("/") { exchange ->
        val body = ByteArray(100_000)
        exchange.sendResponseHeaders(200, body.size.toLong())
        exchange.responseBody.use { it.write(body) }
    }
    server.start()
    try {
        val request = Request.Builder().url("https://127.0.0.1:${server.address.port}/").build()
        val client =
            OkHttpClient.Builder()
                .sslSocketFactory(context.socketFactory, trust.first() as X509TrustManager)
                .hostnameVerifier { _, _ -> true }
                .build()
        client.newCall(request).execute().use { check(it.body.bytes().size == 100_000) }
        val refused = runCatching { OkHttpClient().newCall(request).execute().close() }.exceptionOrNull()
        check(refused is javax.net.ssl.SSLException) { "expected a refused certificate, got $refused" }
    } finally {
        server.stop(0)
    }
}
