// SPDX-License-Identifier: MPL-2.0
package shukan.host

import kotlin.system.exitProcess

/**
 * Command line for trying the host on the Mac:
 *
 *     popular <extension.jar> [data-directory]
 *
 * loads the extension and prints the first page of its popular titles as JSON.
 */
fun main(args: Array<String>) {
    if (args.size < 2 || args[0] != "popular") {
        System.err.println("usage: popular <extension.jar> [data-directory]")
        exitProcess(2)
    }
    val dataDirectory = (args.getOrNull(2) ?: System.getProperty("java.io.tmpdir")) + "/shukan-host"
    println(Bridge.popular(args[1], dataDirectory))
    exitProcess(0)
}
