// SPDX-License-Identifier: MPL-2.0
package shukan.host.real

import com.sun.net.httpserver.HttpServer
import eu.kanade.tachiyomi.network.NetworkHelper
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import shukan.host.SweepPacingInterceptor
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.system.exitProcess

/*
 * Checks the sweep's per-host pacing (SweepPacingInterceptor) against a server on 127.0.0.1, with
 * several processes at once, as the parallel sweep runs. Host names such as `a.test` are resolved to
 * 127.0.0.1 by the test's own DNS, so no outside site is contacted. Run by host/sweep-tests.sh.
 *
 *     SweepPacingCheckKt                     runs every check, starting child processes of itself
 *     SweepPacingCheckKt child <args>        one child (see [child])
 */

private const val GAP = 400L
private const val SLACK = 60L

private class Arrival(val at: Long, val host: String, val path: String)

private val failures = mutableListOf<String>()

private fun expect(condition: Boolean, what: String) {
    println((if (condition) "ok    " else "FAIL  ") + what)
    if (!condition) failures += what
}

private fun loopbackClient(helper: NetworkHelper): OkHttpClient =
    helper.client.newBuilder()
        .dns(object : Dns {
            override fun lookup(hostname: String) = listOf(InetAddress.getByName("127.0.0.1"))
        })
        .build()

private fun get(client: OkHttpClient, url: String) =
    client.newCall(Request.Builder().url(url).build()).execute().use { it.body.string() }

fun main(args: Array<String>) {
    if (args.firstOrNull() == "child") {
        child(args.drop(1))
        exitProcess(0)
    }
    if (args.firstOrNull() == "hold") {
        // `hold <file> <readyFile>`: keeps the file locked until killed.
        java.io.RandomAccessFile(args[1], "rw").use { file ->
            file.channel.lock().use {
                File(args[2]).writeText("")
                Thread.sleep(600_000)
            }
        }
        exitProcess(0)
    }
    val arrivals = CopyOnWriteArrayList<Arrival>()
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.executor = Executors.newCachedThreadPool()
    server.createContext("/") { exchange ->
        arrivals += Arrival(System.currentTimeMillis(), exchange.requestHeaders.getFirst("Host").substringBefore(':'), exchange.requestURI.path)
        val target = exchange.requestURI.rawQuery?.removePrefix("to=")
        if (exchange.requestURI.path == "/redirect" && target != null) {
            exchange.responseHeaders.add("Location", "http://$target:${server.address.port}/final")
            exchange.sendResponseHeaders(302, -1)
        } else {
            val body = "ok".toByteArray()
            exchange.sendResponseHeaders(200, body.size.toLong())
            exchange.responseBody.use { it.write(body) }
        }
        exchange.close()
    }
    server.start()
    val port = server.address.port
    val work = Files.createTempDirectory("shukan-pacing-check").toFile()

    // Off unless asked for: the client the app and the contract tests use has no pacing.
    System.clearProperty(SweepPacingInterceptor.DIRECTORY_PROPERTY)
    expect(NetworkHelper().client.networkInterceptors.none { it is SweepPacingInterceptor }, "no pacing without ${SweepPacingInterceptor.DIRECTORY_PROPERTY}")

    fun scenario(name: String, vararg specs: String, afterGo: (List<Process>) -> Unit = {}): List<Arrival> {
        arrivals.clear()
        val directory = File(work, name)
        val go = File(work, "$name.go")
        val processes = specs.mapIndexed { i, spec ->
            val ready = File(work, "$name.$i.ready")
            val java = File(System.getProperty("java.home"), "bin/java").path
            ready to ProcessBuilder(
                java, "-cp", System.getProperty("java.class.path"), "shukan.host.real.SweepPacingCheckKt",
                "child", directory.path, GAP.toString(), port.toString(), ready.path, go.path, "$name-$i", spec,
            ).inheritIO().start()
        }
        // Start every child's requests at once, after each has warmed up.
        val deadline = System.currentTimeMillis() + 120_000
        while (processes.any { !it.first.exists() } && System.currentTimeMillis() < deadline) Thread.sleep(20)
        go.writeText("")
        afterGo(processes.map { it.second })
        for ((_, process) in processes) {
            if (!process.waitFor(120, TimeUnit.SECONDS)) process.destroyForcibly()
            expect(process.exitValue() == 0, "$name: child process succeeded")
        }
        return arrivals.filter { !it.host.startsWith("warm") }.sortedBy { it.at }
    }

    fun gaps(list: List<Arrival>) = list.zipWithNext { a, b -> b.at - a.at }

    // 1. One host, three processes, three requests each: every start at least GAP after the previous.
    val same = scenario("same", "a.test/1,a.test/2,a.test/3", "a.test/4,a.test/5,a.test/6", "a.test/7,a.test/8,a.test/9")
    expect(same.size == 9, "same host: 9 requests arrived (${same.size})")
    expect(gaps(same).all { it >= GAP - SLACK }, "same host across processes: gaps ${gaps(same)} >= ${GAP - SLACK} ms")

    // 2. Three hosts, one process each: they do not wait for each other.
    val independent = scenario("independent", "h1.test/1,h1.test/2", "h2.test/1,h2.test/2", "h3.test/1,h3.test/2")
    expect(independent.size == 6, "independent hosts: 6 requests arrived (${independent.size})")
    for (host in listOf("h1.test", "h2.test", "h3.test")) {
        val own = independent.filter { it.host == host }
        expect(gaps(own).all { it >= GAP - SLACK }, "independent hosts: $host gap ${gaps(own)} >= ${GAP - SLACK} ms")
    }
    val span = independent.last().at - independent.first().at
    expect(span < GAP * 2 - SLACK, "independent hosts: all done in $span ms, under ${GAP * 2 - SLACK} (serial would be ${GAP * 5})")

    // 3. A redirect is paced on the host it goes to; the host it comes from does not wait.
    val redirect = scenario("redirect", "b.test/first,a.test/redirect?to=b.test")
    val onB = redirect.filter { it.host == "b.test" }
    expect(onB.map { it.path } == listOf("/first", "/final"), "redirect: b.test saw /first then /final (${onB.map { it.path }})")
    expect(gaps(onB).all { it >= GAP - SLACK }, "redirect: b.test gap ${gaps(onB)} >= ${GAP - SLACK} ms")
    val onA = redirect.first { it.host == "a.test" }
    expect(onA.at - onB.first().at < GAP - SLACK, "redirect: a.test was not held back by b.test (${onA.at - onB.first().at} ms)")

    // 4. Waiters that wake up late together (here: every process paused for 2 s, as when the Mac
    //    sleeps) are still let through one gap apart, not all at once.
    fun signal(name: String, processes: List<Process>) {
        for (process in processes) ProcessBuilder("kill", "-$name", process.pid().toString()).start().waitFor()
    }
    val paused = scenario("paused", "p.test/1,p.test/2,p.test/3", "p.test/4,p.test/5,p.test/6", "p.test/7,p.test/8,p.test/9") { children ->
        Thread.sleep(GAP / 2)
        signal("STOP", children)
        Thread.sleep(2000)
        signal("CONT", children)
    }
    expect(paused.size == 9, "paused: 9 requests arrived (${paused.size})")
    expect(gaps(paused).all { it >= GAP - SLACK }, "paused and resumed: gaps ${gaps(paused)} >= ${GAP - SLACK} ms")

    // 5. A last time far in the future (the clock was set back) does not hold a host up.
    val clockDirectory = File(work, "clock").apply { mkdirs() }
    java.io.RandomAccessFile(File(clockDirectory, "k.test.gap"), "rw").use { it.writeLong(System.currentTimeMillis() + 3_600_000) }
    expect(SweepPacingInterceptor(clockDirectory, GAP).tryAdmit("k.test") == 0L, "clock set back: a stale future time is ignored")
    expect(SweepPacingInterceptor(clockDirectory, GAP).tryAdmit("k.test") > 0L, "clock set back: the next request waits again")

    // 6. A request waiting for the host's lock (held by another process) stops when its call is cancelled.
    run {
        val lockDirectory = File(work, "held").apply { mkdirs() }
        val ready = File(work, "held.ready")
        val holder = ProcessBuilder(
            File(System.getProperty("java.home"), "bin/java").path, "-cp", System.getProperty("java.class.path"),
            "shukan.host.real.SweepPacingCheckKt", "hold", File(lockDirectory, "l.test.gap").path, ready.path,
        ).inheritIO().start()
        while (!ready.exists() && holder.isAlive) Thread.sleep(20)
        System.setProperty(SweepPacingInterceptor.DIRECTORY_PROPERTY, lockDirectory.path)
        val client = loopbackClient(NetworkHelper())
        System.clearProperty(SweepPacingInterceptor.DIRECTORY_PROPERTY)
        val call = client.newCall(Request.Builder().url("http://l.test:$port/locked").build())
        val finished = CountDownLatch(1)
        var error: Throwable? = null
        val started = System.currentTimeMillis()
        Thread {
            try {
                call.execute().close()
            } catch (e: IOException) {
                error = e
            }
            finished.countDown()
        }.start()
        Thread.sleep(300)
        expect(finished.count == 1L, "held lock: the request waits while another process holds the host's lock")
        call.cancel()
        expect(finished.await(2, TimeUnit.SECONDS) && error != null, "held lock: cancelling ends the wait (${error?.message})")
        expect(System.currentTimeMillis() - started < 1500, "held lock: it ended promptly")
        holder.destroyForcibly().waitFor()
    }

    // 7. A request waiting for its slot stops when its call is cancelled.
    arrivals.clear()
    System.setProperty(SweepPacingInterceptor.DIRECTORY_PROPERTY, File(work, "cancel").path)
    System.setProperty(SweepPacingInterceptor.GAP_PROPERTY, "5000")
    val client = loopbackClient(NetworkHelper())
    get(client, "http://c.test:$port/1")
    val call = client.newCall(Request.Builder().url("http://c.test:$port/2").build())
    val finished = CountDownLatch(1)
    var error: Throwable? = null
    val started = System.currentTimeMillis()
    Thread {
        try {
            call.execute().close()
        } catch (e: IOException) {
            error = e
        }
        finished.countDown()
    }.start()
    Thread.sleep(200)
    call.cancel()
    expect(finished.await(2, TimeUnit.SECONDS) && error != null, "cancel: a waiting request ends with an error (${error?.message})")
    expect(System.currentTimeMillis() - started < 1500, "cancel: it ended long before its slot")
    expect(arrivals.none { it.path == "/2" }, "cancel: the cancelled request never reached the server")
    System.clearProperty(SweepPacingInterceptor.DIRECTORY_PROPERTY)
    System.clearProperty(SweepPacingInterceptor.GAP_PROPERTY)

    server.stop(0)
    work.deleteRecursively()
    println(if (failures.isEmpty()) "pacing checks passed" else "${failures.size} pacing check(s) FAILED")
    exitProcess(if (failures.isEmpty()) 0 else 1)
}

/** `child <pacingDir> <gapMs> <port> <readyFile> <goFile> <name> <host/path,...>`: requests in order, after a warm-up. */
private fun child(args: List<String>) {
    val (directory, gap, port, ready, go, name, spec) = args
    System.setProperty(SweepPacingInterceptor.DIRECTORY_PROPERTY, directory)
    System.setProperty(SweepPacingInterceptor.GAP_PROPERTY, gap)
    val helper = NetworkHelper()
    check(helper.client.networkInterceptors.any { it is SweepPacingInterceptor }) { "pacing is not installed" }
    val client = loopbackClient(helper)
    get(client, "http://warm-$name.test:$port/warm")
    File(ready).writeText("")
    while (!File(go).exists()) Thread.sleep(5)
    for (target in spec.split(',')) get(client, "http://${target.substringBefore('/')}:$port/${target.substringAfter('/')}")
}

private operator fun <T> List<T>.component6() = this[5]
private operator fun <T> List<T>.component7() = this[6]
