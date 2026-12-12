// SPDX-License-Identifier: MPL-2.0
package shukan.host.real

import shukan.host.Bridge
import java.io.File
import kotlin.system.exitProcess

/*
 * Sends the request documents in a file (one JSON per line) to `Bridge.call` and prints each answer.
 * For looking at one real call by hand, e.g. fetching a page to see what the host really receives:
 *
 *     ProbeKt <requests.txt>
 */
fun main(args: Array<String>) {
    for (line in File(args[0]).readLines().filter { it.isNotBlank() }) {
        println(Bridge.call(line).take(30000))
    }
    exitProcess(0)
}
