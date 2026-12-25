// SPDX-License-Identifier: MPL-2.0
package shukan.host.shims

import okhttp3.brotli.Brotli
import okio.Buffer
import okio.BufferedSource
import okio.Source
import okio.Timeout
import okio.buffer
import org.brotli.dec.BrotliInputStream
import java.io.File
import java.util.Base64
import kotlin.random.Random
import kotlin.system.exitProcess

/*
 * Tests of the Brotli stand-in, as a plain program like ShimTests.kt: the system's decoder must read
 * what the decoder in Java reads, and refuse what it refuses. Arguments: more Brotli files to compare.
 */

/** Text about nothing, compressed with `brotli -q 11`, so with references to Brotli's own dictionary. */
private const val SAMPLE =
    "oWAMQGSVwJtW60g4U/VLTjTGFU95g5CVuS1EzgwrTGwfODlzNXTnBocagAeZB1ZgT4v5nrJWmULQ/odfsrEUk0bHp3CyKD1tjiAgnyUa/B++j8BvAw=="

/** Gives the data in pieces of one to [most] bytes, as a slow connection does. */
private class Pieces(
    private val data: ByteArray,
    private val most: Int,
) : Source {
    private val random = Random(1)
    private var position = 0
    var closed = false

    override fun read(
        sink: Buffer,
        byteCount: Long,
    ): Long {
        if (position == data.size) return -1
        val count = minOf(random.nextInt(1, most + 1).toLong(), byteCount, (data.size - position).toLong()).toInt()
        sink.write(data, position, count)
        position += count
        return count.toLong()
    }

    override fun timeout() = Timeout.NONE

    override fun close() {
        closed = true
    }
}

private fun native(source: BufferedSource) = runCatching { Brotli.decompress(source).buffer().use { it.readByteArray() } }

private fun java(data: ByteArray) = runCatching { BrotliInputStream(data.inputStream()).use { it.readBytes() } }

fun main(arguments: Array<String>) {
    var failures = 0

    fun check(
        name: String,
        passed: Boolean,
    ) {
        if (!passed) failures++
        println("  ${if (passed) "ok  " else "FAIL"}  $name")
    }

    val sample = Base64.getDecoder().decode(SAMPLE)
    val source = Brotli.decompress(Buffer().write(sample))
    check("the system's decoder is in use (${source.javaClass.name})", source.javaClass.name == "okhttp3.brotli.BrotliSource")
    source.close()
    check("a source closed early can be closed again", runCatching { source.close() }.isSuccess)
    check("reading a closed source fails", runCatching { source.read(Buffer(), 1) }.isFailure)
    check("the sample's text", native(Buffer().write(sample)).getOrNull()?.decodeToString()?.endsWith("Paper Crane and the following world, 月光 ") == true)
    check("nothing at all is refused", native(Buffer()).isFailure && java(ByteArray(0)).isFailure)

    for (data in listOf(sample) + arguments.map { File(it).readBytes() }) {
        val expected = java(data).getOrThrow()
        val label = "${data.size} -> ${expected.size} bytes"
        check("$label: in one piece", native(Buffer().write(data)).getOrThrow().contentEquals(expected))
        for (most in listOf(1, 7, 5000)) {
            val pieces = Pieces(data, most)
            check("$label: in pieces of up to $most, then closed", native(pieces.buffer()).getOrThrow().contentEquals(expected) && pieces.closed)
        }
        check("$label: bytes after the end are ignored", native(Buffer().write(data).writeUtf8("more")).getOrThrow().contentEquals(expected))

        val random = Random(7)
        var refused = 0
        var different = 0
        repeat(400) { round ->
            val damaged =
                if (round % 2 == 0) data.copyOf(random.nextInt(data.size)) else data.clone().also { it[random.nextInt(data.size)] = random.nextInt().toByte() }
            val ours = native(Buffer().write(damaged)).getOrNull()
            val theirs = java(damaged)
            if (theirs.isFailure) refused++
            // Java's decoder also refuses a complete stream with something after it; the system's ignores that.
            val complete = theirs.exceptionOrNull()?.cause?.message == "Unused bytes after end"
            if (!complete && !(ours contentEquals theirs.getOrNull())) different++
        }
        check("$label: 400 damaged copies are treated the same ($refused refused, $different different)", different == 0)
    }
    if (failures > 0) {
        println("$failures failed")
        exitProcess(1)
    }
    println("all passed")
}
