// SPDX-License-Identifier: MPL-2.0
package shukan.host.shims

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Html
import android.os.LocaleList
import android.text.Layout
import android.text.SpannableString
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.CharacterStyle
import android.text.style.MetricAffectingSpan
import app.cash.quickjs.QuickJs
import app.cash.quickjs.QuickJsException
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.Locale
import java.util.Random
import java.util.zip.CRC32
import java.util.zip.Deflater
import kotlin.system.exitProcess

/*
 * Tests of the Android stand-ins that use the native backend (android.graphics, android.text,
 * app.cash.quickjs), as a plain program like the contract tests:
 *
 *     ShimTestsKt          (run by host/shim-tests.sh, which sets -Dshukan.natives; in the Simulator
 *                           through the app's Debug launch, see app/Shukan/Diagnostics/DebugLaunch.swift)
 *
 * The descrambling checks cut a synthetic picture into tiles, shuffle them the way image-scrambling
 * sites do, write and read it back through PNG, and put it together again with Canvas; the result
 * must equal the original pixel for pixel, as it does on Android. Exit code 0 means every check passed.
 */

private var failures = 0
private var checks = 0

private fun check(name: String, ok: Boolean, detail: () -> String = { "" }) {
    checks++
    if (ok) {
        println("  ok    $name")
    } else {
        failures++
        println("  FAIL  $name\n${detail().prependIndent("        ")}")
    }
}

private fun checkThrows(name: String, type: Class<out Throwable>, block: () -> Unit) {
    val thrown = try {
        block()
        null
    } catch (e: Throwable) {
        e
    }
    check(name, thrown != null && type.isInstance(thrown)) { "threw $thrown" }
}

private fun pixels(bitmap: Bitmap): IntArray {
    val out = IntArray(bitmap.width * bitmap.height)
    bitmap.getPixels(out, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
    return out
}

private fun firstDifference(a: IntArray, b: IntArray, width: Int): String {
    if (a.size != b.size) return "sizes ${a.size} and ${b.size}"
    val i = a.indices.firstOrNull { a[it] != b[it] } ?: return "none"
    return "first at (${i % width}, ${i / width}): %08x, expected %08x; %d differ".format(
        a[i], b[i], a.indices.count { a[it] != b[it] },
    )
}

/** An opaque picture with no two neighbouring pixels alike, so any misplaced pixel shows. */
private fun noise(width: Int, height: Int, seed: Long): Bitmap {
    val random = Random(seed)
    val colors = IntArray(width * height) { 0xFF000000.toInt() or random.nextInt(0x1000000) }
    return Bitmap.createBitmap(colors, width, height, Bitmap.Config.ARGB_8888)
}

private fun png(bitmap: Bitmap): ByteArray = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()

private fun decode(bytes: ByteArray): Bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)!!

/** A PNG written by hand: 8-bit RGB (type 2) or grey (type 0), with no colour space chunk. */
private fun handMadePng(width: Int, height: Int, grey: Boolean, value: (Int, Int) -> Int): ByteArray {
    val out = ByteArrayOutputStream()
    out.write(byteArrayOf(0x89.toByte(), 'P'.code.toByte(), 'N'.code.toByte(), 'G'.code.toByte(), 13, 10, 26, 10))
    fun chunk(type: String, data: ByteArray) {
        out.write(ByteBuffer.allocate(4).putInt(data.size).array())
        val body = type.toByteArray() + data
        out.write(body)
        out.write(ByteBuffer.allocate(4).putInt(CRC32().also { it.update(body) }.value.toInt()).array())
    }
    chunk("IHDR", ByteBuffer.allocate(13).putInt(width).putInt(height).put(8).put(if (grey) 0 else 2).put(0).put(0).put(0).array())
    val raw = ByteArrayOutputStream()
    for (y in 0 until height) {
        raw.write(0)
        for (x in 0 until width) {
            val c = value(x, y)
            if (grey) {
                raw.write(c and 0xFF)
            } else {
                raw.write((c shr 16) and 0xFF)
                raw.write((c shr 8) and 0xFF)
                raw.write(c and 0xFF)
            }
        }
    }
    val deflater = Deflater().apply { setInput(raw.toByteArray()); finish() }
    val buffer = ByteArray(raw.size() + 1024)
    chunk("IDAT", buffer.copyOf(deflater.deflate(buffer)))
    chunk("IEND", ByteArray(0))
    return out.toByteArray()
}

private fun graphics() {
    println("android.graphics")

    // --- Descrambling: tiles shuffled, through PNG, put back with drawBitmap(src, Rect, Rect, null).
    val original = noise(203, 157, 1) // not a multiple of the tile size: the edges stay in place, as on the sites
    val columns = 4
    val rows = 4
    val tileW = original.width / columns
    val tileH = original.height / rows
    val order = (0 until columns * rows).shuffled(Random(7))
    val scrambled = Bitmap.createBitmap(original.width, original.height, Bitmap.Config.ARGB_8888)
    Canvas(scrambled).apply {
        drawBitmap(original, 0f, 0f, null) // the uncut edges
        for ((to, from) in order.withIndex()) {
            val src = Rect().apply { set((from % columns) * tileW, (from / columns) * tileH, (from % columns + 1) * tileW, (from / columns + 1) * tileH) }
            val dst = Rect().apply { set((to % columns) * tileW, (to / columns) * tileH, (to % columns + 1) * tileW, (to / columns + 1) * tileH) }
            drawBitmap(original, src, dst, null)
        }
    }
    check("scrambling changes the picture", !pixels(scrambled).contentEquals(pixels(original)))
    val received = decode(png(scrambled))
    check("PNG keeps every pixel", pixels(received).contentEquals(pixels(scrambled))) {
        firstDifference(pixels(received), pixels(scrambled), received.width)
    }
    val restored = Bitmap.createBitmap(received.width, received.height, Bitmap.Config.ARGB_8888)
    Canvas(restored).apply {
        drawBitmap(received, 0f, 0f, null)
        for ((to, from) in order.withIndex()) {
            val src = Rect((to % columns) * tileW, (to / columns) * tileH, (to % columns + 1) * tileW, (to / columns + 1) * tileH)
            val dst = Rect((from % columns) * tileW, (from / columns) * tileH, (from % columns + 1) * tileW, (from / columns + 1) * tileH)
            drawBitmap(received, src, dst, null)
        }
    }
    check("descrambled with Rect -> Rect equals the original pixel for pixel", pixels(restored).contentEquals(pixels(original))) {
        firstDifference(pixels(restored), pixels(original), original.width)
    }

    // The other common way: cut each tile out with createBitmap and draw it at an offset.
    val restored2 = Bitmap.createBitmap(received.width, received.height, Bitmap.Config.ARGB_8888)
    Canvas(restored2).apply {
        drawBitmap(received, 0f, 0f, null)
        for ((to, from) in order.withIndex()) {
            val tile = Bitmap.createBitmap(received, (to % columns) * tileW, (to / columns) * tileH, tileW, tileH)
            drawBitmap(tile, ((from % columns) * tileW).toFloat(), ((from / columns) * tileH).toFloat(), null)
            tile.recycle()
        }
    }
    check("descrambled with createBitmap + drawBitmap(x, y) equals the original", pixels(restored2).contentEquals(pixels(original))) {
        firstDifference(pixels(restored2), pixels(original), original.width)
    }

    // Quarter turns and mirroring (with save/translate/rotate/scale and a RectF destination) are exact.
    val small = noise(5, 3, 2)
    val turned = Bitmap.createBitmap(3, 5, Bitmap.Config.ARGB_8888)
    Canvas(turned).apply {
        save()
        translate(1.5f, 2.5f)
        rotate(-90f)
        drawBitmap(small, Rect(0, 0, 5, 3), RectF(-2.5f, -1.5f, 2.5f, 1.5f), null)
        restore()
    }
    val expectedTurn = IntArray(15) { i -> small.getPixel(4 - i / 3, i % 3) }
    check("rotate(-90) moves every pixel to its turned place", pixels(turned).contentEquals(expectedTurn)) {
        firstDifference(pixels(turned), expectedTurn, 3)
    }
    val mirrored = Bitmap.createBitmap(5, 3, Bitmap.Config.ARGB_8888)
    Canvas(mirrored).apply {
        scale(-1f, 1f, 2.5f, 0f)
        drawBitmap(small, 0f, 0f, null)
    }
    val expectedMirror = IntArray(15) { i -> small.getPixel(4 - i % 5, i / 5) }
    check("scale(-1, 1) mirrors exactly", pixels(mirrored).contentEquals(expectedMirror)) {
        firstDifference(pixels(mirrored), expectedMirror, 5)
    }

    // Clip, drawColor, a translucent paint, partly outside source rectangles.
    val clipped = Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888)
    Canvas(clipped).apply {
        drawColor(Color.WHITE)
        clipRect(1f, 1f, 3f, 3f)
        drawColor(Color.BLACK)
    }
    check("clipRect limits drawColor", clipped.getPixel(0, 0) == Color.WHITE && clipped.getPixel(1, 1) == Color.BLACK && clipped.getPixel(3, 3) == Color.WHITE)
    val blended = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
    Canvas(blended).apply {
        drawColor(Color.WHITE)
        drawBitmap(Bitmap.createBitmap(intArrayOf(Color.BLACK), 1, 1, Bitmap.Config.ARGB_8888), 0f, 0f, Paint().apply { alpha = 128 })
    }
    check("a paint with alpha 128 blends black over white to grey", Color.red(blended.getPixel(0, 0)) in 126..128 && Color.alpha(blended.getPixel(0, 0)) == 255) {
        "%08x".format(blended.getPixel(0, 0))
    }
    val edge = Bitmap.createBitmap(4, 1, Bitmap.Config.ARGB_8888)
    Canvas(edge).drawBitmap(noise(2, 1, 3), Rect(-2, 0, 2, 1), Rect(0, 0, 4, 1), null)
    check("source pixels outside the bitmap are not drawn", edge.getPixel(0, 0) == 0 && edge.getPixel(1, 0) == 0 && edge.getPixel(2, 0) != 0)

    // Scaling.
    val doubled = Bitmap.createScaledBitmap(small, 10, 6, false)
    check("createScaledBitmap without filter repeats pixels", (0 until 60).all { doubled.getPixel(it % 10, it / 10) == small.getPixel(it % 10 / 2, it / 10 / 2) })
    val smooth = Bitmap.createScaledBitmap(Bitmap.createBitmap(intArrayOf(Color.BLACK, Color.WHITE), 2, 1, Bitmap.Config.ARGB_8888), 4, 1, true)
    check("createScaledBitmap with filter blends neighbours", Color.red(smooth.getPixel(1, 0)) in 1..254 && smooth.getPixel(0, 0) == Color.BLACK) {
        (0 until 4).joinToString { "%08x".format(smooth.getPixel(it, 0)) }
    }
    fun stretched(paint: Paint?) =
        Bitmap.createBitmap(4, 1, Bitmap.Config.ARGB_8888).also {
            Canvas(it).drawBitmap(Bitmap.createBitmap(intArrayOf(Color.BLACK, Color.WHITE), 2, 1, Bitmap.Config.ARGB_8888), null, Rect(0, 0, 4, 1), paint)
        }
    check("a new Paint smooths a scaled bitmap, as on Android 10", listOf(Paint(), Paint(0), Paint().apply { isFilterBitmap = false; reset() }).all { Color.red(stretched(it).getPixel(1, 0)) in 1..254 })
    check("without a paint, or with the filter off, pixels are repeated", listOf(null, Paint().apply { isFilterBitmap = false }, Paint().apply { flags = 0 }).all { stretched(it).getPixel(1, 0) == Color.BLACK })
    check("a new Paint is anti-aliased, one made with flags only if they say so", Paint().isAntiAlias && !Paint(0).isAntiAlias && Paint(Paint.ANTI_ALIAS_FLAG).isAntiAlias)
    check("an immutable bitmap at its own size is returned as is", Bitmap.createScaledBitmap(small, 5, 3, true) === small)
    checkThrows("Canvas refuses an immutable bitmap", IllegalStateException::class.java) { Canvas(small) }
    for ((name, copy) in listOf("a part" to Bitmap.createBitmap(small, 1, 0, 3, 2), "a scaled copy" to Bitmap.createScaledBitmap(small, 10, 6, true))) {
        check("$name of an immutable bitmap can be drawn on, like Android's", copy.isMutable && runCatching {
            Canvas(copy).drawColor(Color.RED)
            copy.getPixel(2, 1)
        }.getOrNull() == Color.RED)
    }
    checkThrows("a recycled bitmap cannot be read", IllegalStateException::class.java) {
        noise(1, 1, 4).apply { recycle() }.getPixel(0, 0)
    }

    // Decoding.
    val bytes = handMadePng(3, 2, grey = false) { x, y -> intArrayOf(0x102030, 0xFF8000, 0x00FF7F, 0x7F7F7F, 0x010203, 0xFEFDFC)[y * 3 + x] }
    val plain = decode(bytes)
    check("a PNG without a colour space decodes to its exact values", (0 until 6).all { plain.getPixel(it % 3, it / 3) == (0xFF000000.toInt() or intArrayOf(0x102030, 0xFF8000, 0x00FF7F, 0x7F7F7F, 0x010203, 0xFEFDFC)[it]) }) {
        (0 until 6).joinToString { "%08x".format(plain.getPixel(it % 3, it / 3)) }
    }
    check("an opaque PNG decodes without alpha", !plain.hasAlpha() && !plain.isMutable && plain.config == Bitmap.Config.ARGB_8888)
    val grey = decode(handMadePng(2, 1, grey = true) { x, _ -> if (x == 0) 0 else 255 })
    check("a grey PNG decodes to black and white", grey.getPixel(0, 0) == Color.BLACK && grey.getPixel(1, 0) == Color.WHITE) {
        "%08x %08x".format(grey.getPixel(0, 0), grey.getPixel(1, 0))
    }
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    check("inJustDecodeBounds gives the size and type only", BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds) == null && bounds.outWidth == 3 && bounds.outHeight == 2 && bounds.outMimeType == "image/png")
    val big = png(noise(64, 48, 5))
    val half = BitmapFactory.decodeStream(big.inputStream(), null, BitmapFactory.Options().apply { inSampleSize = 2; inMutable = true })!!
    check("inSampleSize 2 halves the size and inMutable gives a mutable bitmap", half.width == 32 && half.height == 24 && half.isMutable)
    check("bytes that are not an image decode to null", BitmapFactory.decodeByteArray(ByteArray(100) { it.toByte() }, 0, 100) == null && BitmapFactory.decodeStream(ByteArray(0).inputStream()) == null)

    // A small file that declares 16000 x 16000 pixels is refused before they are allocated.
    val filler = Random(6)
    val huge = handMadePng(200, 200, grey = true) { _, _ -> filler.nextInt(256) } // ImageIO wants a file of some size
    ByteBuffer.wrap(huge).putInt(16, 16_000).putInt(20, 16_000).putInt(29, CRC32().also { it.update(huge, 12, 17) }.value.toInt())
    for (sample in listOf(1, 4)) {
        checkThrows("an image with too many pixels is refused (inSampleSize $sample)", OutOfMemoryError::class.java) {
            BitmapFactory.decodeByteArray(huge, 0, huge.size, BitmapFactory.Options().apply { inSampleSize = sample })
        }
    }
    check("its size can still be read", BitmapFactory.decodeByteArray(huge, 0, huge.size, bounds) == null && bounds.outWidth == 16_000 && bounds.outHeight == 16_000)

    // Alpha through PNG.
    val translucent = Bitmap.createBitmap(intArrayOf(0x00000000, 0xFF336699.toInt(), 0x80FF0000.toInt()), 3, 1, Bitmap.Config.ARGB_8888)
    val back = decode(png(translucent))
    check("PNG keeps transparency", back.hasAlpha() && back.getPixel(0, 0) == 0 && back.getPixel(1, 0) == 0xFF336699.toInt() && back.getPixel(2, 0) ushr 24 == 0x80 && Color.red(back.getPixel(2, 0)) >= 253) {
        (0 until 3).joinToString { "%08x".format(back.getPixel(it, 0)) }
    }

    // JPEG (and WEBP_LOSSY) are lossy: same size, close colours; WEBP is written losslessly.
    val photo = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888).apply { eraseColor(0xFF4080C0.toInt()) }
    for (format in listOf(Bitmap.CompressFormat.JPEG, Bitmap.CompressFormat.WEBP_LOSSY)) {
        val jpeg = ByteArrayOutputStream().also { check("compress $format returns true", photo.compress(format, 90, it)) }.toByteArray()
        val decoded = decode(jpeg)
        val c = decoded.getPixel(16, 16)
        check("$format decodes to the same size and about the same colour", decoded.width == 32 && decoded.height == 32 &&
            Math.abs(Color.red(c) - 0x40) <= 3 && Math.abs(Color.green(c) - 0x80) <= 3 && Math.abs(Color.blue(c) - 0xC0) <= 3) {
            "%dx%d %08x".format(decoded.width, decoded.height, c)
        }
    }
    val webp = ByteArrayOutputStream().also { original.compress(Bitmap.CompressFormat.WEBP, 80, it) }.toByteArray()
    check("WEBP is written losslessly", pixels(decode(webp)).contentEquals(pixels(original)))
    val halfRed = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888).apply { eraseColor(0x80FF0000.toInt()) }
    val overBlack = decode(ByteArrayOutputStream().also { halfRed.compress(Bitmap.CompressFormat.JPEG, 100, it) }.toByteArray())
    check("JPEG shows a translucent picture over black",
        overBlack.getPixel(8, 8).let { Color.red(it) in 124..132 && Color.green(it) < 4 && Color.alpha(it) == 255 } &&
            halfRed.getPixel(8, 8) == 0x80FF0000.toInt()) { Integer.toHexString(overBlack.getPixel(8, 8)) }
    checkThrows("compress refuses quality 101", IllegalArgumentException::class.java) { photo.compress(Bitmap.CompressFormat.JPEG, 101, ByteArrayOutputStream()) }

    check("Color.parseColor", Color.parseColor("#FF0000") == Color.RED && Color.parseColor("#80112233") == 0x80112233.toInt() && Color.parseColor("navy") == 0xFF000080.toInt())

    // Clipping: an empty rectangle, and a rectangle under a rotation (exactly the pixels inside it).
    val empty = Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888)
    Canvas(empty).apply {
        check("clipRect with an inverted rectangle returns false", !clipRect(1f, 1f, 0f, 0f))
        drawColor(Color.BLACK)
    }
    check("nothing is drawn through an empty clip", pixels(empty).all { it == 0 })
    val diamond = Bitmap.createBitmap(21, 21, Bitmap.Config.ARGB_8888)
    Canvas(diamond).apply {
        drawColor(Color.WHITE)
        save()
        rotate(45f, 10.5f, 10.5f)
        clipRect(3.5f, 3.5f, 17.5f, 17.5f)
        drawColor(Color.BLACK)
        drawBitmap(Bitmap.createBitmap(21, 21, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) }, 0f, 0f, null)
        restore()
        drawColor(0x00000000)
    }
    check("a clip under rotate(45) is a diamond, not its bounding box",
        diamond.getPixel(0, 0) == Color.WHITE && diamond.getPixel(20, 20) == Color.WHITE && diamond.getPixel(10, 10) == Color.RED &&
            diamond.getPixel(10, 1) == Color.RED && diamond.getPixel(2, 2) == Color.WHITE) {
        "%08x %08x %08x %08x".format(diamond.getPixel(0, 0), diamond.getPixel(10, 10), diamond.getPixel(10, 1), diamond.getPixel(2, 2))
    }
    val afterRestore = Bitmap.createBitmap(3, 3, Bitmap.Config.ARGB_8888)
    Canvas(afterRestore).apply {
        save()
        rotate(30f)
        clipRect(0f, 0f, 1f, 1f)
        restore()
        drawColor(Color.BLUE)
    }
    check("restore removes a rotated clip", pixels(afterRestore).all { it == Color.BLUE })

    // FILTER_BITMAP_FLAG: bilinear when scaling, still exact for whole-pixel copies.
    val pair = Bitmap.createBitmap(intArrayOf(Color.BLACK, Color.WHITE), 2, 1, Bitmap.Config.ARGB_8888)
    val stretched = Bitmap.createBitmap(4, 1, Bitmap.Config.ARGB_8888)
    Canvas(stretched).drawBitmap(pair, null, Rect(0, 0, 4, 1), Paint(Paint.FILTER_BITMAP_FLAG))
    check("a filtering paint blends when scaling", Color.red(stretched.getPixel(1, 0)) in 1..254 && Color.red(stretched.getPixel(2, 0)) in 1..254) {
        (0 until 4).joinToString { "%08x".format(stretched.getPixel(it, 0)) }
    }
    val nearest = Bitmap.createBitmap(4, 1, Bitmap.Config.ARGB_8888)
    Canvas(nearest).drawBitmap(pair, null, Rect(0, 0, 4, 1), null)
    check("no paint samples the nearest pixel", pixels(nearest).contentEquals(intArrayOf(Color.BLACK, Color.BLACK, Color.WHITE, Color.WHITE)))
    val filteredCopy = Bitmap.createBitmap(original.width, original.height, Bitmap.Config.ARGB_8888)
    Canvas(filteredCopy).apply {
        rotate(90f, 0f, 0f)
        rotate(-90f, 0f, 0f)
        drawBitmap(original, Rect(0, 0, original.width, original.height), RectF(0f, 0f, original.width.toFloat(), original.height.toFloat()), Paint(Paint.FILTER_BITMAP_FLAG))
    }
    check("a filtering paint still copies whole pixels exactly", pixels(filteredCopy).contentEquals(pixels(original))) {
        firstDifference(pixels(filteredCopy), pixels(original), original.width)
    }

    // Configs without alpha.
    val rgb565 = Bitmap.createBitmap(2, 1, Bitmap.Config.RGB_565)
    rgb565.setPixel(0, 0, 0x80FF0000.toInt())
    check("an RGB_565 pixel is opaque and 5-6-5", rgb565.getPixel(0, 0) == 0xFFFF0000.toInt() && !rgb565.hasAlpha()) { "%08x".format(rgb565.getPixel(0, 0)) }
    rgb565.setPixel(1, 0, 0xFF123456.toInt())
    check("RGB_565 keeps 5, 6 and 5 bits", rgb565.getPixel(1, 0) == 0xFF103452.toInt()) { "%08x".format(rgb565.getPixel(1, 0)) }
    val onto565 = Bitmap.createBitmap(1, 1, Bitmap.Config.RGB_565)
    Canvas(onto565).apply {
        drawColor(Color.WHITE)
        drawBitmap(Bitmap.createBitmap(intArrayOf(0x80FF0000.toInt()), 1, 1, Bitmap.Config.ARGB_8888), 0f, 0f, null)
    }
    check("drawing translucent red onto white RGB_565 stays opaque", Color.alpha(onto565.getPixel(0, 0)) == 255 && Color.red(onto565.getPixel(0, 0)) == 255 && Color.green(onto565.getPixel(0, 0)) in 120..135) {
        "%08x".format(onto565.getPixel(0, 0))
    }
    val noAlphaSource = Bitmap.createBitmap(intArrayOf(0x00FF0000), 1, 1, Bitmap.Config.ARGB_8888).copy(Bitmap.Config.ARGB_8888, true).apply { setHasAlpha(false) }
    val overWhite = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
    Canvas(overWhite).drawBitmap(noAlphaSource, 0f, 0f, null)
    check("a source with setHasAlpha(false) draws as opaque", overWhite.getPixel(0, 0) == Color.RED) { "%08x".format(overWhite.getPixel(0, 0)) }
    val copied = translucent.copy(Bitmap.Config.RGB_565, false)
    check("copy to RGB_565 makes every pixel opaque", pixels(copied).all { it ushr 24 == 255 } && !copied.hasAlpha())
}

private fun text() {
    println("android.text and text drawing")
    val paint = TextPaint().apply {
        color = Color.BLACK
        textSize = 36f
        typeface = Typeface.DEFAULT_BOLD
        isAntiAlias = true
    }
    val short = paint.measureText("Hello")
    check("measureText grows with the text", short > 30 && paint.measureText("Hello, world") > short) { "$short" }
    val metrics = paint.fontMetrics
    check("font metrics: ascent above, descent below the baseline", metrics.ascent < 0 && metrics.descent > 0 && metrics.top <= metrics.ascent) {
        "${metrics.ascent} ${metrics.descent} ${metrics.top}"
    }
    val text = Html.fromHtml("<p>The title</p><p>Some alt text that is long enough to wrap onto more than one line at this width.<br>Last line</p>", Html.FROM_HTML_MODE_LEGACY)
    check("Html.fromHtml keeps Android's paragraph breaks", text.toString().startsWith("The title\n\nSome alt") && text.toString().contains("width.\nLast line")) {
        text.toString().replace("\n", "\\n")
    }
    val layout = StaticLayout(text, paint, 600, Layout.Alignment.ALIGN_NORMAL, 1.1f, 0f, true)
    check("StaticLayout wraps to the width", layout.lineCount >= 5 && (0 until layout.lineCount).all { layout.getLineWidth(it) <= 600 }) {
        (0 until layout.lineCount).joinToString { "${layout.getLineStart(it)}-${layout.getLineEnd(it)}:${layout.getLineWidth(it)}" }
    }
    check("StaticLayout height is the sum of its lines", layout.height == layout.getLineBottom(layout.lineCount - 1) && layout.height > layout.lineCount * 36)
    val built = StaticLayout.Builder.obtain(text, 0, text.length, paint, 600).setAlignment(Layout.Alignment.ALIGN_CENTER).build()
    check("StaticLayout.Builder lays out the same lines", built.lineCount == StaticLayout(text, paint, 600, Layout.Alignment.ALIGN_CENTER, 1f, 0f, true).lineCount)

    val page = Bitmap.createBitmap(700, layout.height + 50, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(page)
    canvas.drawColor(Color.WHITE)
    canvas.save()
    canvas.translate(50f, 25f)
    layout.draw(canvas)
    canvas.restore()
    val inked = pixels(page).count { it != Color.WHITE }
    val outside = (0 until page.height).sumOf { y -> (0 until 50).count { x -> page.getPixel(x, y) != Color.WHITE } }
    check("StaticLayout.draw puts ink on the page, inside its margins", inked > 2000 && outside == 0) { "inked $inked, outside $outside" }
    check("the drawn page stays opaque", pixels(page).all { it ushr 24 == 255 })

    // Offsets into the whole source, the end offset, and a zero width.
    val source = "prefixTEXT suffix"
    val ranged = StaticLayout.Builder.obtain(source, 6, 10, paint, 600).build()
    check("a ranged layout keeps the whole source and reports offsets into it",
        ranged.text.toString() == source && ranged.getLineStart(0) == 6 && ranged.getLineEnd(ranged.lineCount - 1) == 10) {
        "${ranged.text} ${ranged.getLineStart(0)} ${ranged.getLineEnd(ranged.lineCount - 1)}"
    }
    check("getLineStart(getLineCount()) is the end offset", ranged.getLineStart(ranged.lineCount) == 10 && layout.getLineStart(layout.lineCount) == text.length)
    val narrow = StaticLayout("ab😀", paint, 0, Layout.Alignment.ALIGN_NORMAL, 1f, 0f, false)
    check("width 0 puts one character on each line", narrow.lineCount == 3 && narrow.getLineStart(2) == 2 && narrow.getLineEnd(2) == 4) {
        (0 until narrow.lineCount).joinToString { "${narrow.getLineStart(it)}-${narrow.getLineEnd(it)}" }
    }
    val plainWidth = Paint().apply { textSize = 30f }.measureText("Wide text")
    val scaled = Paint().apply { textSize = 30f; textScaleX = 2f }.measureText("Wide text")
    val spaced = Paint().apply { textSize = 30f; letterSpacing = 0.5f }.measureText("Wide text")
    check("textScaleX and letterSpacing change the measured width", Math.abs(scaled / plainWidth - 2f) < 0.05f && spaced > plainWidth + 30f * 0.5f * 7) {
        "$plainWidth $scaled $spaced"
    }
    val slanted = Bitmap.createBitmap(120, 60, Bitmap.Config.ARGB_8888)
    Canvas(slanted).drawText("I", 50f, 50f, Paint().apply { textSize = 50f; textSkewX = -0.5f })
    val inkTop = (0 until 120).filter { x -> (0 until 20).any { y -> slanted.getPixel(x, y) != 0 } }
    val inkBottom = (0 until 120).filter { x -> (40 until 50).any { y -> slanted.getPixel(x, y) != 0 } }
    check("textSkewX -0.5 slants the text to the right", inkTop.isNotEmpty() && inkBottom.isNotEmpty() && inkTop.average() > inkBottom.average() + 5) {
        "${inkTop.average()} ${inkBottom.average()}"
    }
    check("Html.escapeHtml writes one reference per character", Html.escapeHtml("a<😀") == "a&lt;&#128512;") { Html.escapeHtml("a<😀") }

    val line = Bitmap.createBitmap(300, 60, Bitmap.Config.ARGB_8888)
    Canvas(line).apply {
        drawColor(Color.WHITE)
        drawText("Centre", 150f, 45f, Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 30f; textAlign = Paint.Align.CENTER; color = Color.RED })
    }
    val xs = (0 until 300).filter { x -> (0 until 60).any { y -> line.getPixel(x, y) != Color.WHITE } }
    check("drawText with Align.CENTER centres the text", xs.isNotEmpty() && Math.abs((xs.first() + xs.last()) / 2 - 150) <= 4) { "${xs.firstOrNull()}..${xs.lastOrNull()}" }
    check("drawText uses the paint's colour", (0 until 300 * 60).any { line.getPixel(it % 300, it / 300) == Color.RED })
    val outline = Bitmap.createBitmap(100, 60, Bitmap.Config.ARGB_8888)
    Canvas(outline).drawText("O", 20f, 50f, Paint().apply { textSize = 50f; style = Paint.Style.STROKE; strokeWidth = 2f })
    check("Style.STROKE draws an outline (the inside stays empty)", pixels(outline).count { it != 0 } in 50..1500) { "${pixels(outline).count { it != 0 }}" }

    val looks = listOf<Pair<String, Paint.() -> Unit>>("plain" to {}, "slanted" to { textSkewX = -0.4f }, "wide" to { textScaleX = 1.8f }, "spaced" to { letterSpacing = 0.3f }, "bold" to { isFakeBoldText = true })
    for ((name, look) in looks) {
        val wrong = listOf("a", "x.", "Ag", "'", "_", "一", " b ", "😀").filter { name == "plain" || it != "😀" }.mapNotNull { sample ->
            val paint = Paint().apply { textSize = 40f }.apply(look)
            val sheet = Bitmap.createBitmap(300, 160, Bitmap.Config.ARGB_8888)
            Canvas(sheet).drawText(sample, 80f, 80f, paint)
            val drawn = Rect(300, 160, 0, 0)
            pixels(sheet).forEachIndexed { i, pixel ->
                if (pixel != 0) drawn.set(minOf(drawn.left, i % 300), minOf(drawn.top, i / 300), maxOf(drawn.right, i % 300 + 1), maxOf(drawn.bottom, i / 300 + 1))
            }
            drawn.offset(-80, -80)
            val told = Rect().also { paint.getTextBounds(sample, 0, sample.length, it) }
            val off = maxOf(Math.abs(told.left - drawn.left), Math.abs(told.top - drawn.top), Math.abs(told.right - drawn.right), Math.abs(told.bottom - drawn.bottom))
            // CoreText's box is a little loose around slanted letters.
            if (off > if (name == "slanted") 8 else 1) "\"$sample\" $told, drawn $drawn" else null
        }
        check("getTextBounds is the box around the drawn letters ($name)", wrong.isEmpty()) { wrong.joinToString("; ") }
    }
    val fontFile = java.io.File.createTempFile("font", ".ttf")
    java.io.File("/System/Library/Fonts/Supplemental/Impact.ttf").copyTo(fontFile, overwrite = true)
    val fromFile = Paint().apply { textSize = 40f; typeface = Typeface.createFromFile(fontFile) }
    val inItsFont = fromFile.measureText("Hello")
    val bold = Typeface.create(fromFile.typeface, Typeface.BOLD)
    val inBold = Paint(fromFile).apply { typeface = bold }.measureText("Hello")
    check("Typeface.createFromFile uses the file's font", inItsFont != Paint().apply { textSize = 40f }.measureText("Hello"))
    fontFile.delete()
    check("a font stays loaded after its file is deleted, also in bold", fromFile.measureText("Hello") == inItsFont &&
        Paint(fromFile).apply { typeface = bold }.measureText("Hello") == inBold)
    checkThrows("Typeface.createFromFile refuses a missing file", RuntimeException::class.java) { Typeface.createFromFile(fontFile) }

    val blank = Rect(1, 2, 3, 4).also { Paint().getTextBounds("  ", 0, 2, it) }
    check("getTextBounds of blank text is empty", blank == Rect()) { "$blank" }
}

/** A typeface span like the ones extensions set for characters their default font lacks. */
private class TypefaceSpan(private val typeface: Typeface) : MetricAffectingSpan() {
    override fun updateMeasureState(textPaint: TextPaint) {
        textPaint.typeface = typeface
    }

    override fun updateDrawState(tp: TextPaint) {
        tp.typeface = typeface
    }
}

private fun spans() {
    println("android.text spans, Paint.hasGlyph, LocaleList")
    val text = SpannableString("Hello world")
    val bold = TypefaceSpan(Typeface.DEFAULT_BOLD)
    val marker = Any()
    text.setSpan(bold, 0, 5, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    text.setSpan(marker, 6, 11, Spanned.SPAN_INCLUSIVE_INCLUSIVE)
    check("SpannableString keeps its text", text.toString() == "Hello world" && text.length == 11)
    check("getSpans filters by type", text.getSpans(0, 11, MetricAffectingSpan::class.java).toList() == listOf(bold) &&
        text.getSpans(0, 11, CharacterStyle::class.java).size == 1 && text.getSpans(0, 11, Any::class.java).size == 2)
    check("a span that only meets the range at its edge is left out", text.getSpans(5, 6, Any::class.java).isEmpty() &&
        text.getSpans(5, 5, Any::class.java).toList() == listOf(bold))
    check("span start, end and flags", text.getSpanStart(bold) == 0 && text.getSpanEnd(bold) == 5 &&
        text.getSpanFlags(marker) == Spanned.SPAN_INCLUSIVE_INCLUSIVE && text.getSpanStart(Any()) == -1)
    check("nextSpanTransition stops at span edges", text.nextSpanTransition(0, 11, null) == 5 &&
        text.nextSpanTransition(5, 11, null) == 6 && text.nextSpanTransition(0, 11, String::class.java) == 11)
    val part = text.subSequence(3, 8) as SpannableString
    check("subSequence clips the spans", part.toString() == "lo wo" && part.getSpanStart(bold) == 0 && part.getSpanEnd(bold) == 2 &&
        part.getSpanStart(marker) == 3 && part.getSpanEnd(marker) == 5)
    text.setSpan(bold, 1, 2, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    check("setting a span again moves it", text.getSpanStart(bold) == 1 && text.getSpans(0, 11, Any::class.java).size == 2)
    text.removeSpan(marker)
    check("removeSpan removes it", text.getSpans(0, 11, Any::class.java).toList() == listOf(bold))
    checkThrows("setSpan past the end throws", IndexOutOfBoundsException::class.java) { text.setSpan(marker, 3, 12, 0) }

    val paint = TextPaint().apply { textSize = 30f }
    check("hasGlyph: a letter the font has", paint.hasGlyph("A"))
    check("hasGlyph: CJK, through the system's fallback fonts", paint.hasGlyph("漢"))
    check("hasGlyph: an unassigned code point has none", !paint.hasGlyph("\u0378"))
    check("hasGlyph: empty text has none", !paint.hasGlyph(""))

    // The steps of an extension's text-page interceptor: HTML to text, a typeface span on a character
    // (it spans those the default font lacks), a StaticLayout of the spanned text, drawn and saved as PNG.
    val plain = Html.fromHtml("A title &amp; some <i>alt</i> text 漢字", Html.FROM_HTML_MODE_LEGACY).toString()
    val spanned = SpannableString(plain)
    spanned.setSpan(TypefaceSpan(Typeface.create("Courier", Typeface.NORMAL)), plain.indexOf('漢'), plain.indexOf('漢') + 1,
        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    val layout = StaticLayout(spanned, paint, 300, Layout.Alignment.ALIGN_NORMAL, 1.1f, 2f, true)
    val page = Bitmap.createBitmap(400, layout.height + 50, Bitmap.Config.ARGB_8888)
    Canvas(page).apply {
        drawColor(Color.WHITE)
        save()
        translate(50f, 25f)
        layout.draw(this)
        restore()
    }
    val png = ByteArrayOutputStream().also { page.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    val decoded = BitmapFactory.decodeByteArray(png, 0, png.size)
    check("a StaticLayout of a SpannableString draws and saves as PNG",
        layout.text === spanned && layout.lineCount >= 2 && decoded != null && pixels(decoded).count { it != Color.WHITE } > 500) {
        "lines ${layout.lineCount}, png ${png.size} bytes"
    }

    val locales = LocaleList.getDefault()
    check("LocaleList.getDefault holds the default locale", locales.size() >= 1 && locales.get(0) == Locale.getDefault() && locales.get(locales.size()) == null)
}

private fun quickJs() {
    println("app.cash.quickjs")
    QuickJs.create().use { js ->
        check("a whole number is an Integer", js.evaluate("1 + 2") == 3)
        check("a fraction is a Double", js.evaluate("1 / 4") == 0.25)
        check("a large number is a Double", js.evaluate("2 ** 40") == 1099511627776.0)
        check("a string is a String", js.evaluate("'x' + 1") == "x1")
        check("text keeps every character", js.evaluate("'日本語 😀'") == "日本語 😀")
        check("a boolean is a Boolean", js.evaluate("1 < 2") == true)
        check("undefined and null are null", js.evaluate("undefined") == null && js.evaluate("null") == null)
        check("other objects are null", js.evaluate("({a: 1})") == null)
        val array = js.evaluate("[1, 'a', [true, null]]")
        check("an array is an Object[]", array is Array<*> && array[0] == 1 && array[1] == "a" && (array[2] as Array<*>)[0] == true && (array[2] as Array<*>)[1] == null)
        js.evaluate("var window = {}; window.__NUXT__ = {data: [1, 2]};")
        check("state is kept between scripts", js.evaluate("JSON.stringify(window.__NUXT__)") == "{\"data\":[1,2]}")
        checkThrows("a syntax error is a QuickJsException", QuickJsException::class.java) { js.evaluate("function (") }
        checkThrows("an array element whose getter throws is a QuickJsException", QuickJsException::class.java) {
            js.evaluate("var a = [1, 2]; Object.defineProperty(a, 1, { get() { throw new Error('getter') } }); a")
        }
        // JavaScriptCore does not count a Proxy as an array, so it comes back as an object: null, no crash.
        val proxy = runCatching {
            js.evaluate("new Proxy([], { get(t, k) { if (k === 'length') throw new Error('length'); return t[k] } })")
        }
        check("a Proxy whose length throws does not crash", (proxy.isSuccess && proxy.getOrNull() == null) || proxy.exceptionOrNull() is QuickJsException) {
            "$proxy"
        }
        check("the context still works after a failed conversion", js.evaluate("[3][0]") == 3)
        checkThrows("a thrown error is a QuickJsException", QuickJsException::class.java) { js.evaluate("throw new Error('boom')") }
        val message = try {
            js.evaluate("throw new TypeError('boom')")
            ""
        } catch (e: QuickJsException) {
            e.message ?: ""
        }
        check("the exception says what the script threw", message.contains("TypeError") && message.contains("boom")) { message }
    }
    val closed = QuickJs.create().also { it.close() }
    checkThrows("a closed instance refuses to run", IllegalStateException::class.java) { closed.evaluate("1") }
    closed.close()
    check("closing twice is harmless", true)
    val other = QuickJs.create()
    check("instances do not share globals", other.evaluate("typeof window") == "undefined")
    other.close()
}

private fun runAll(): String {
    failures = 0
    checks = 0
    graphics()
    text()
    spans()
    quickJs()
    println()
    return if (failures == 0) "ALL OK ($checks checks)" else "$failures of $checks checks FAILED"
}

fun main() {
    val summary = runAll()
    println(summary)
    if (failures != 0) exitProcess(1)
}

/** For the app's Debug launch (`--sweep <any file> --runner shukan/host/shims/ShimTestsKt`), to run these in the Simulator. */
fun runFromFile(@Suppress("UNUSED_PARAMETER") path: String): String {
    val summary = runAll()
    println(summary)
    return summary
}
