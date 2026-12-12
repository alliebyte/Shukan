// SPDX-License-Identifier: MPL-2.0
package com.squareup.zstd.okio

import okio.Sink
import okio.Source

/**
 * Stands in for the Okio zstd codec that extensions call, with static methods, to cache data
 * they fetch in a private file on disk and read back later.
 *
 * This is an identity pass-through, NOT real zstd: compress returns the sink unchanged and
 * decompress returns the source unchanged, so the bytes on disk are the plain bytes. A file
 * written by a real zstd encoder would not decode here, and a file written here would not
 * decode with a real zstd decoder. That is acceptable only because the cache is private to
 * this app and goes stale after three days, so it is never shared with another reader and
 * is soon replaced. A real decoder (for example a pure-Java one) would need an approved
 * dependency instead.
 *
 * Same class name and static shape as the original, because the extensions' compiled code
 * refers to it that way.
 */
object OkioZstd {
    @JvmStatic
    fun zstdCompress(sink: Sink): Sink = sink

    @JvmStatic
    fun zstdDecompress(source: Source): Source = source
}
