// SPDX-License-Identifier: MPL-2.0
package shukan.host.real

import shukan.host.contract.TestServer
import java.io.File
import kotlin.system.exitProcess

/*
 * The contract tests' local site, on its own, for the parallel sweep's self-test and benchmark
 * (tools/sweep-selftest.py). No outside site is involved.
 *
 *     SweepFixtureServerKt <latencyMs> <requestLog> [port]
 *
 * Prints its base address, then logs `<epoch ms> <tab> <Host header> <tab> <path>` for every request
 * until its stdin closes.
 */
fun main(args: Array<String>) {
    val log = File(args[1]).apply { writeText("") }
    val lock = Any()
    TestServer(args[0].toLong(), port = args.getOrNull(2)?.toInt() ?: 0) { exchange ->
        val line = "${System.currentTimeMillis()}\t${exchange.requestHeaders.getFirst("Host")}\t${exchange.requestURI.path}\n"
        synchronized(lock) { log.appendText(line) }
    }.use { server ->
        println(server.baseUrl)
        System.out.flush()
        while (System.`in`.read() >= 0) Unit
    }
    exitProcess(0)
}
