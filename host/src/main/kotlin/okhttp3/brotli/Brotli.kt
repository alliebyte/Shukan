// SPDX-License-Identifier: MPL-2.0
package okhttp3.brotli

import okhttp3.CompressionInterceptor
import okhttp3.Gzip
import okio.Buffer
import okio.BufferedSource
import okio.Source
import okio.Timeout
import okio.source
import org.brotli.dec.BrotliInputStream
import shukan.host.natives.Natives
import java.io.IOException

/**
 * Stands in for OkHttp's own `okhttp3.brotli.Brotli`, which decompresses with a library in Java: slow
 * without a JIT, above all the first time, when it unpacks its dictionary. This one uses the system's
 * decoder ([Natives]), and that library only where the native half is missing.
 *
 * Same class names and shapes as the originals, because the extensions' compiled code refers to them.
 */
object Brotli : CompressionInterceptor.DecompressionAlgorithm {
    override val encoding: String = "br"

    override fun decompress(compressedSource: BufferedSource): Source {
        val handle =
            try {
                Natives.brotliOpen()
            } catch (_: LinkageError) {
                0L
            }
        if (handle == 0L) return BrotliInputStream(compressedSource.inputStream()).source()
        return BrotliSource(compressedSource, BrotliStream(handle))
    }
}

/** Accepts Brotli and gzip answers. */
object BrotliInterceptor : CompressionInterceptor(Brotli, Gzip)

/** Owns the native decoder; also what frees it when nobody closes the source. */
private class BrotliStream(
    private var handle: Long,
) : Runnable {
    @Synchronized
    fun decode(
        input: ByteArray,
        offset: Int,
        length: Int,
        last: Boolean,
        output: ByteArray,
        limit: Int,
        used: IntArray,
    ): Int {
        check(handle != 0L) { "closed" }
        return Natives.brotliDecode(handle, input, offset, length, last, output, limit, used)
    }

    @Synchronized
    override fun run() {
        if (handle != 0L) Natives.brotliClose(handle)
        handle = 0L
    }
}

private class BrotliSource(
    private val compressed: BufferedSource,
    private val stream: BrotliStream,
) : Source {
    private val cleanable = Natives.Leftovers.CLEANER.register(this, stream)
    private val input = ByteArray(PIECE)
    private val output = ByteArray(PIECE)
    private val used = IntArray(1)
    private var position = 0
    private var limit = 0
    private var inputEnded = false
    private var outputEnded = false

    // The last piece filled its space: there may be more without reading any input.
    private var outputWaiting = false

    override fun read(
        sink: Buffer,
        byteCount: Long,
    ): Long {
        require(byteCount >= 0L) { "byteCount < 0: $byteCount" }
        if (byteCount == 0L) return 0L
        if (outputEnded) return -1L
        val space = minOf(byteCount, output.size.toLong()).toInt()
        while (true) {
            if (position == limit && !outputWaiting && !inputEnded) {
                val count = compressed.read(input)
                position = 0
                limit = maxOf(count, 0)
                inputEnded = count == -1
            }
            val written = stream.decode(input, position, limit - position, inputEnded, output, space, used)
            when {
                written > 0 -> {
                    position += used[0]
                    outputWaiting = written == space
                    sink.write(output, 0, written)
                    return written.toLong()
                }
                written == Natives.BROTLI_END -> {
                    outputEnded = true
                    cleanable.clean()
                    return -1L
                }
                // Damaged, cut off, or no way forward.
                written == Natives.BROTLI_FAILED || (used[0] == 0 && (inputEnded || position < limit)) -> {
                    throw IOException("Brotli stream decoding failed")
                }
                else -> {
                    position += used[0]
                    outputWaiting = false
                }
            }
        }
    }

    override fun timeout(): Timeout = compressed.timeout()

    override fun close() {
        cleanable.clean()
        compressed.close()
    }

    private companion object {
        const val PIECE = 8192
    }
}
