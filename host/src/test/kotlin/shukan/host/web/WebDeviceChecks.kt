// SPDX-License-Identifier: MPL-2.0
package shukan.host.web

import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import eu.kanade.tachiyomi.network.NetworkHelper
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import shukan.host.Bridge
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/*
 * Checks of the WebView stand-in and the Cloudflare solver against the app's real WebKit views, run
 * inside the app (a Debug build in the Simulator) through the launch arguments
 *
 *     --sweep <file> --runner shukan/host/web/WebDeviceChecksKt --classpath <host test classes>
 *
 * The file's first line is the address of a local fixture site with the pages these checks load
 * (/wv/page, /wv/bridge, /wv/echo-cookies, /wv/redirect-js and a Cloudflare-like check at /cf-test).
 */

private val lines = StringBuilder()
private var failures = 0
private var checks = 0

private fun check(
    name: String,
    ok: Boolean,
    detail: () -> String = { "" },
) {
    checks++
    val line = if (ok) "  ok    $name" else "  FAIL  $name ${detail()}".also { failures++ }
    println(line)
    lines.appendLine(line)
}

private class Loads : WebViewClient() {
    val finished = LinkedBlockingQueue<String>()
    val decisions = LinkedBlockingQueue<String>()

    override fun onPageFinished(
        view: WebView,
        url: String,
    ) {
        finished.put(url)
    }

    override fun shouldOverrideUrlLoading(
        view: WebView,
        request: WebResourceRequest,
    ): Boolean {
        val url = request.url.toString()
        decisions.put(url)
        return url.contains("moved=1")
    }
}

class Reporter {
    val reports = LinkedBlockingQueue<String>()

    @JavascriptInterface
    fun report(
        text: String,
        number: Int,
    ) {
        reports.put("$text|$number|${Thread.currentThread().name}")
    }
}

fun runFromFile(path: String): String {
    val base = File(path).readLines().first().trim().removeSuffix("/")
    val data = Files.createTempDirectory("web-device-checks").toFile()
    Bridge.call(
        buildJsonObject {
            put("id", "init")
            put("method", "host.init")
            put(
                "args",
                buildJsonObject {
                    put("dataDirectory", data.path)
                    put("contractVersion", 1)
                },
            )
        }.toString(),
    )
    check("the app's web views are available", WebKit.available())

    val loads = Loads()
    val consoles = LinkedBlockingQueue<String>()
    val view = WebView(null)
    view.settings.javaScriptEnabled = true
    view.webViewClient = loads
    view.webChromeClient =
        object : WebChromeClient() {
            override fun onConsoleMessage(consoleMessage: ConsoleMessage): Boolean {
                consoles.put(consoleMessage.message())
                return true
            }
        }

    view.loadUrl("$base/wv/page")
    val first = loads.finished.poll(15, TimeUnit.SECONDS)
    check("loadUrl finishes", first == "$base/wv/page") { "$first" }
    val title = LinkedBlockingQueue<String>()
    view.evaluateJavascript("document.title") { title.put(it ?: "<null>") }
    check("evaluateJavascript: a string comes back JSON-quoted", title.poll(10, TimeUnit.SECONDS) == "\"WebView Fixture\"")
    val values = LinkedBlockingQueue<String>()
    for (script in listOf("1 + 1", "({a: [1, 'x']})", "undefined", "true")) {
        view.evaluateJavascript(script) { values.put(it ?: "<null>") }
    }
    val results = (1..4).map { values.poll(10, TimeUnit.SECONDS) }
    check("evaluateJavascript: numbers, objects, undefined, booleans", results == listOf("2", "{\"a\":[1,\"x\"]}", "null", "true")) { "$results" }
    // A script's document.cookie reaches WebKit's store (and so the host) a moment after the load.
    var cookies = ""
    for (attempt in 1..30) {
        cookies = CookieManager.getInstance().getCookie(base).orEmpty()
        if (cookies.contains("wvcookie=")) break
        Thread.sleep(100)
    }
    check("cookies from the server and from the page's script reach CookieManager",
        cookies.contains("wvserver=1") && cookies.contains("wvcookie=set-by-js")) { cookies }

    val reporter = Reporter()
    view.addJavascriptInterface(reporter, "ShukanTest")
    view.loadUrl("$base/wv/bridge")
    val report = reporter.reports.poll(15, TimeUnit.SECONDS)
    check("the page calls a JavaScript interface, on JavaBridge", report == "Bridge Fixture|42|JavaBridge") { "$report" }
    check("console output reaches the WebChromeClient", consoles.poll(5, TimeUnit.SECONDS) == "hello console")

    view.settings.blockNetworkLoads = true
    view.loadDataWithBaseURL("$base/", "<html><body><script>ShukanTest.report(location.host, 7)</script></body></html>", "text/html", "UTF-8", null)
    val dataReport = reporter.reports.poll(15, TimeUnit.SECONDS)
    val host = "$base/".toHttpUrl().let { "${it.host}:${it.port}" }
    check("loadDataWithBaseURL runs the page at the base address", dataReport == "$host|7|JavaBridge") { "$dataReport" }
    view.settings.blockNetworkLoads = false

    CookieManager.getInstance().setCookie(base, "seeded=yes; Path=/")
    loads.finished.clear()
    view.loadUrl("$base/wv/echo-cookies")
    loads.finished.poll(15, TimeUnit.SECONDS)
    val echoed = LinkedBlockingQueue<String>()
    view.evaluateJavascript("document.title") { echoed.put(it ?: "") }
    val echo = echoed.poll(10, TimeUnit.SECONDS).orEmpty()
    check("a cookie set through CookieManager is sent with the WebView's load", echo.contains("seeded=yes")) { echo }

    loads.finished.clear()
    loads.decisions.clear()
    view.loadUrl("$base/wv/redirect-js")
    loads.finished.poll(15, TimeUnit.SECONDS)
    val asked = loads.decisions.poll(10, TimeUnit.SECONDS)
    val after = loads.finished.poll(3, TimeUnit.SECONDS)
    check("shouldOverrideUrlLoading is asked about the page's own navigation", asked?.contains("moved=1") == true) { "$asked" }
    check("and returning true keeps the WebView where it was", after == null) { "$after" }
    view.destroy()

    val solved = CountDownLatch(1)
    var answer = ""
    Thread {
        try {
            val client = Injekt.get<NetworkHelper>().client
            client.newCall(Request.Builder().url("$base/cf-test").build()).execute().use { answer = "${it.code} ${it.body.string()}" }
        } catch (e: Exception) {
            answer = e.toString()
        }
        solved.countDown()
    }.start()
    check("a Cloudflare-like check is passed by the hidden web view", solved.await(60, TimeUnit.SECONDS) && answer == "200 cleared") { answer }
    val agent = Clearances.userAgentFor("$base/".toHttpUrl()).orEmpty()
    check("with WebKit's own Safari User-Agent", agent.contains("Safari") && agent.contains("AppleWebKit")) { agent }

    val summary = if (failures == 0) "ALL OK ($checks checks)" else "$failures of $checks checks FAILED"
    lines.appendLine(summary)
    println(summary)
    return summary
}
