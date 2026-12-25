// SPDX-License-Identifier: MPL-2.0
// Shūkan: the native backend of the Android stand-ins that need the operating system. The C side is
// in app/Shukan/Natives/ (ImageIO and CoreGraphics for images, CoreText for text, JavaScriptCore for
// JavaScript):
//
// - in the app, the VM's starter (app/Shukan/ShukanJava.c) registers these methods right after the
//   VM has started (RegisterNatives), so nothing is loaded by name;
// - on the Mac, the same C files are built into a dylib (host/build.gradle.kts, task nativeLibrary)
//   and loaded from the path in the system property `shukan.natives`; the test scripts set it.
//
// Without either, the methods throw UnsatisfiedLinkError, which reaches the extension as an error.
package shukan.host.natives;

public final class Natives {
    /** Indices into the `info` array of {@link #decodeImage}. */
    public static final int INFO_WIDTH = 0;
    public static final int INFO_HEIGHT = 1;
    public static final int INFO_HAS_ALPHA = 2;
    public static final int INFO_OPAQUE = 3;
    public static final int INFO_TYPE = 4;
    public static final int INFO_COUNT = 5;

    /** Values of info[INFO_TYPE]. */
    public static final int TYPE_UNKNOWN = 0;
    public static final int TYPE_JPEG = 1;
    public static final int TYPE_PNG = 2;
    public static final int TYPE_WEBP = 3;
    public static final int TYPE_GIF = 4;
    public static final int TYPE_HEIF = 5;
    public static final int TYPE_BMP = 6;
    public static final int TYPE_AVIF = 7;

    /** Formats of {@link #encodeImage}. */
    public static final int FORMAT_JPEG = 0;
    public static final int FORMAT_PNG = 1;

    static {
        String path = System.getProperty("shukan.natives");
        if (path != null && !path.isEmpty()) {
            System.load(path);
        }
    }

    private Natives() {}

    /** Frees native objects whose Java owner was never closed. One for all kinds: each has a thread. */
    public static final class Leftovers {
        public static final java.lang.ref.Cleaner CLEANER = java.lang.ref.Cleaner.create();

        private Leftovers() {}
    }

    /**
     * Decodes the first image in data[offset, offset+length). Returns its pixels as Android colour
     * ints (0xAARRGGBB, not premultiplied), row by row, or null if the bytes are not an image or
     * `boundsOnly` is set. Fills `info` (INFO_COUNT ints) either way: width and height (0 if not an
     * image), whether there is an alpha channel, whether every pixel is opaque, and the file type.
     * `sampleSize` > 1 shrinks the image by that factor in each direction.
     */
    public static native int[] decodeImage(byte[] data, int offset, int length, int sampleSize,
                                           boolean boundsOnly, int[] info);

    /**
     * Encodes width x height Android colour ints as a JPEG (quality 0..100) or PNG file. JPEG drops
     * alpha (the picture over black, as Android does); PNG keeps it if hasAlpha. Null on failure.
     */
    public static native byte[] encodeImage(int[] pixels, int width, int height, boolean hasAlpha,
                                            int format, int quality);

    // Text. A font is (family, file, style): a family name ("sans-serif", "serif", "monospace" or a
    // font's name) or, if file is set, that font file; style is Typeface.BOLD / ITALIC bits. scaleX, skewX
    // and letterSpacing are Paint's textScaleX, textSkewX and letterSpacing (in ems).

    /** Opens a font file for {@link FontFile}: a CGFontRef to give to {@link #fontClose}, or 0 if it is not a font. */
    static native long fontOpen(String path);

    static native void fontClose(long font);

    /**
     * Writes [width, ascent (negative), descent, leading, top (negative), bottom] of text into out, then
     * the box around its drawn glyphs [left, top, right, bottom], y down from the baseline (all 0 for
     * blank text).
     */
    public static native void textMeasure(String text, String family, FontFile file, int style, float size,
                                          float scaleX, float skewX, float letterSpacing, float[] out);

    /**
     * Where text breaks into lines no wider than width: the end offset (UTF-16) of each line. Where not
     * even one character fits, each line holds one character.
     */
    public static native int[] textBreak(String text, String family, FontFile file, int style, float size,
                                         float scaleX, float skewX, float letterSpacing, float width);

    /**
     * Whether the font, or the font CoreText falls back to for the text, has a glyph for every
     * character of text (false for empty text).
     */
    public static native boolean textHasGlyph(String text, String family, FontFile file, int style);

    /**
     * Draws one line of text with its baseline starting at (x, y), transformed by matrix (Canvas's six
     * values), into the pixels of a bitmap `bitmapWidth` wide, touching only the device rectangle
     * [left, right) x [top, bottom). paintStyle and join are Paint.Style and Paint.Join ordinals.
     */
    public static native void textDraw(int[] pixels, int bitmapWidth, int left, int top, int right, int bottom,
                                       String text, String family, FontFile file, int style, float size,
                                       float scaleX, float skewX, float letterSpacing, int color,
                                       int paintStyle, float strokeWidth, int join, boolean antiAlias,
                                       float x, float y, float[] matrix);

    /** A new JavaScript global context; release it with {@link #jsClose}. */
    public static native long jsCreate();

    /** Runs a script in the context; see app/Shukan/Natives/ShukanJavaScript.c for the result types. */
    public static native Object jsEvaluate(long context, String script, String fileName);

    public static native void jsClose(long context);

    // Brotli (app/Shukan/Natives/ShukanBrotli.c, the Compression framework), used by okhttp3.brotli.Brotli.
    // One handle is one stream; every call on it comes from one thread at a time, brotliClose exactly once.

    /** Values of {@link #brotliDecode} besides a byte count. */
    public static final int BROTLI_END = -1;
    public static final int BROTLI_FAILED = -2;

    /** A new decompressor, or 0 if there is no memory for one. */
    public static native long brotliOpen();

    /**
     * Decompresses in[inOffset, inOffset+inLength) into out, at most outLength bytes; used[0] is how many
     * bytes of the input it took. last: no input follows. Returns the bytes written (0: it needs more
     * input), BROTLI_END after the last ones, or BROTLI_FAILED for data that is not Brotli.
     */
    public static native int brotliDecode(long handle, byte[] in, int inOffset, int inLength, boolean last,
                                          byte[] out, int outLength, int[] used);

    public static native void brotliClose(long handle);

    // HTTP over URLSession (app/Shukan/Natives/ShukanHTTP.m), used by shukan.host.network. One handle is
    // one exchange: one request and its response, redirects not followed, no cookies, cache or
    // credentials kept natively. Every call on a handle comes from one thread at a time, and
    // httpClose is called exactly once.

    /** Values of {@link #httpAwait}. */
    public static final int HTTP_PENDING = 0;
    public static final int HTTP_RESPONSE = 1;
    public static final int HTTP_FAILED = 2;

    /** Values of {@link #httpRead} besides a byte count. */
    public static final int HTTP_READ_NOTHING_YET = 0;
    public static final int HTTP_READ_END = -1;
    public static final int HTTP_READ_FAILED = -2;

    /** Domains in {@link #httpFailure}. */
    public static final int HTTP_DOMAIN_NONE = 0;
    public static final int HTTP_DOMAIN_URL = 1;
    public static final int HTTP_DOMAIN_POSIX = 2;
    public static final int HTTP_DOMAIN_OTHER = 3;
    /** Errors of the transport itself: 1 = temporary storage limit, 2 = temporary storage I/O. */
    public static final int HTTP_DOMAIN_SHUKAN = 4;

    /** True when the native HTTP transport is linked in (throws UnsatisfiedLinkError otherwise). */
    public static native boolean httpAvailable();

    /**
     * Starts one bodyless exchange. `headers` holds name, value pairs. timeoutMillis is the idle
     * timeout (0 = none). Returns a handle, or 0 if URLSession cannot express the request or route.
     */
    public static native long httpStart(String url, String method, String[] headers, int timeoutMillis);

    /** Waits up to waitMillis for the response head: HTTP_PENDING, HTTP_RESPONSE or HTTP_FAILED. */
    public static native int httpAwait(long handle, int waitMillis);

    public static native int httpStatus(long handle);

    /** Response header name, value pairs as URLSession reports them (repeated fields joined). */
    public static native String[] httpHeaders(long handle);

    /** [error code, domain (HTTP_DOMAIN_*), request body bytes sent, 1 if a response head arrived]. */
    public static native long[] httpFailure(long handle);

    /**
     * Copies up to length body bytes into buffer, waiting up to waitMillis for some: a count,
     * HTTP_READ_NOTHING_YET, HTTP_READ_END or HTTP_READ_FAILED (see httpFailure).
     */
    public static native int httpRead(long handle, byte[] buffer, int offset, int length, int waitMillis);

    public static native void httpCancel(long handle);

    /** Cancels the exchange if it is still running and frees the handle. */
    public static native void httpClose(long handle);

    /**
     * [live exchanges, peak memory for one exchange, largest delivery, disk limit failures,
     * current disk reservation, peak disk reservation across exchanges]. Peaks reset on read.
     */
    public static native long[] httpStats();

    /** Physical footprint of this process in bytes, or -1 when unavailable. For the image probe. */
    public static native long httpProcessFootprint();

    // The channel to the app's web views (app/Shukan/Natives/ShukanWeb.c, shukan.host.web). Messages are
    // UTF-8 JSON objects, one per call.

    /** True when the app has installed its web view handler (false on the Mac and before the app starts it). */
    public static native boolean webAvailable();

    /** Hands one message to the app's web views; false if no handler is installed. Does not block. */
    public static native boolean webSend(byte[] message);

    /** The next message from the app's web views, waiting at most timeoutMillis; null if none came. */
    public static native byte[] webNextEvent(long timeoutMillis);
}
