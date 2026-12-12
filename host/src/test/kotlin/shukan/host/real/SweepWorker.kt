// SPDX-License-Identifier: MPL-2.0
package shukan.host.real

import java.io.File
import java.io.FileDescriptor
import java.io.FileOutputStream
import java.io.PrintStream
import kotlin.system.exitProcess

/*
 * One worker of the parallel sweep (tools/sweep-parallel.py). It starts the host once, then walks one
 * extension at a time, as RealRunner does, for as long as the coordinator sends work:
 *
 *     SweepWorkerKt <workerDirectory>
 *
 * stdin:  `WALK <tab> <sequence number> <tab> <extension.jar>`, one per line; end of input ends the worker.
 * stdout: `READY` once the host is up, then `DONE <tab> <sequence number> <tab> <failed steps> <tab> <reusable 1/0>`
 *         after each walk. Result lines go to `<workerDirectory>/<sequence number>.tsv` as they come,
 *         so the coordinator can keep the rows of a walk that was stopped half way apart.
 * Everything else the host or an extension prints goes to stderr, so it cannot be mistaken for the protocol.
 *
 * A walk with a call that could not be stopped answers `reusable 0`; the coordinator then replaces
 * the process. Pacing and step options are system properties (see Walker and SweepPacingInterceptor).
 */
fun main(args: Array<String>) {
    val directory = File(args[0]).apply { mkdirs() }
    val protocol = PrintStream(FileOutputStream(FileDescriptor.out), true, Charsets.UTF_8)
    System.setOut(System.err)
    // Test hook for the coordinator's self-test: end the process abruptly in the middle of this jar's walk.
    val crashJar = System.getProperty("shukan.sweep.testCrashJar")
    // Test hook: a process that does not end on SIGTERM or end of input (its shutdown never finishes).
    if (System.getProperty("shukan.sweep.testBlockShutdown") != null) {
        Runtime.getRuntime().addShutdownHook(Thread { Thread.sleep(600_000) })
    }

    var rows: File? = null
    val walker = Walker(0) { line ->
        rows!!.appendText(line + "\n")
        if (crashJar != null && line.startsWith("$crashJar\t")) Runtime.getRuntime().halt(70)
    }
    walker.initHost()
    protocol.println("READY")

    val input = System.`in`.bufferedReader(Charsets.UTF_8)
    while (true) {
        val line = input.readLine() ?: break
        val parts = line.split('\t')
        if (parts.size != 3 || parts[0] != "WALK") {
            System.err.println("sweep worker: ignoring unexpected input: $line")
            continue
        }
        val sequence = parts[1]
        rows = File(directory, "$sequence.tsv").apply { writeText("") }
        val failedBefore = walker.failed
        val reusable = walker.walk(parts[2])
        protocol.println("DONE\t$sequence\t${walker.failed - failedBefore}\t${if (reusable) 1 else 0}")
        if (!reusable) break
    }
    protocol.flush()
    exitProcess(0)
}
