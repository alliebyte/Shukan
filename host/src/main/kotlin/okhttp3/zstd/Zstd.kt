// SPDX-License-Identifier: MPL-2.0
package okhttp3.zstd

import okhttp3.CompressionInterceptor
import okio.BufferedSource
import okio.Source

/**
 * Stands in for OkHttp's own `okhttp3.zstd.Zstd`, which decompresses with a native library
 * that has no iOS build. Extensions register `Zstd.INSTANCE` with a `CompressionInterceptor`,
 * which tells every server which encodings the client accepts. A real "zstd" here would invite
 * servers to answer in a format this host cannot read, so this reports an encoding no server
 * will ever use. gzip and Brotli (pure Java) still work.
 *
 * The name must not contain the word "zstd": Cloudflare matches the word anywhere in
 * `Accept-Encoding` and answers in zstd (found on a real site in M3d, when the first name
 * "x-unavailable-encoding" made every Cloudflare page unreadable).
 *
 * Same class name and shape as the original, because the extensions' compiled code refers to it.
 */
object Zstd : CompressionInterceptor.DecompressionAlgorithm {
    override val encoding: String = "x-unavailable-encoding"

    override fun decompress(compressedSource: BufferedSource): Source =
        throw UnsupportedOperationException("zstd decompression is not available in this host")
}
