// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.graphics.Bitmap. The pixels are an int array of Android colour ints (0xAARRGGBB,
// alpha not premultiplied: what getPixels returns on Android), whatever the Config says, but kept to
// what the Config can hold: RGB_565 pixels are opaque with 5-6-5 bit colours, ALPHA_8 pixels have
// alpha only (as getPixel reports them on Android); drawing on
// them is done in Java (Canvas), decoding and encoding by the native backend
// (shukan.host.natives.Natives). What extensions use is covered: creating, cutting, scaling,
// reading and writing pixels, compressing, recycling.
package android.graphics;

import java.io.IOException;
import java.io.OutputStream;
import java.util.Arrays;
import shukan.host.natives.Natives;

public final class Bitmap {
    public static final int DENSITY_NONE = 0;

    public enum Config {
        ALPHA_8(1),
        RGB_565(3),
        @Deprecated ARGB_4444(4),
        ARGB_8888(5),
        RGBA_F16(6),
        HARDWARE(7),
        RGBA_1010102(8);

        final int nativeInt;

        Config(int ni) {
            this.nativeInt = ni;
        }
    }

    public enum CompressFormat {
        JPEG(0),
        PNG(1),
        @Deprecated WEBP(2),
        WEBP_LOSSY(3),
        WEBP_LOSSLESS(4);

        final int nativeInt;

        CompressFormat(int nativeInt) {
            this.nativeInt = nativeInt;
        }
    }

    final int width;
    final int height;
    int[] pixels;
    private Config config;
    private boolean hasAlpha;
    /** Every pixel has alpha 255 (may be false when unsure); lets Canvas copy rows instead of blending. */
    boolean opaque;
    private final boolean mutable;
    private int density = 160;

    Bitmap(int width, int height, int[] pixels, Config config, boolean hasAlpha, boolean opaque, boolean mutable) {
        this.width = width;
        this.height = height;
        this.pixels = pixels;
        this.config = config;
        this.hasAlpha = hasAlpha;
        this.opaque = opaque;
        this.mutable = mutable;
    }

    // ---- Creating ----

    public static Bitmap createBitmap(int width, int height, Config config) {
        return createBitmap(width, height, config, true);
    }

    public static Bitmap createBitmap(int width, int height, Config config, boolean hasAlpha) {
        if (width <= 0 || height <= 0) {
            throw new IllegalArgumentException("width and height must be > 0");
        }
        if (config == Config.HARDWARE) {
            throw new IllegalArgumentException("can't create mutable bitmap with Config.HARDWARE");
        }
        boolean noAlpha = config == Config.RGB_565 || !hasAlpha;
        int[] pixels = new int[checkedSize(width, height)];
        if (noAlpha) {
            Arrays.fill(pixels, 0xFF000000);
        }
        return new Bitmap(width, height, pixels, config, !noAlpha, noAlpha, true);
    }

    public static Bitmap createBitmap(Bitmap source) {
        return createBitmap(source, 0, 0, source.getWidth(), source.getHeight());
    }

    /** The part (x, y, width, height) of source; source itself if that is all of an immutable bitmap, else a mutable copy. */
    public static Bitmap createBitmap(Bitmap source, int x, int y, int width, int height) {
        source.checkRecycled("Can't call createBitmap() on a recycled bitmap");
        if (x < 0) throw new IllegalArgumentException("x must be >= 0");
        if (y < 0) throw new IllegalArgumentException("y must be >= 0");
        if (width <= 0 || height <= 0) throw new IllegalArgumentException("width and height must be > 0");
        if (x + width > source.width) throw new IllegalArgumentException("x + width must be <= bitmap.width()");
        if (y + height > source.height) throw new IllegalArgumentException("y + height must be <= bitmap.height()");
        if (!source.mutable && x == 0 && y == 0 && width == source.width && height == source.height) {
            return source;
        }
        int[] pixels = new int[checkedSize(width, height)];
        for (int row = 0; row < height; row++) {
            System.arraycopy(source.pixels, (y + row) * source.width + x, pixels, row * width, width);
        }
        return new Bitmap(width, height, pixels, source.config, source.hasAlpha, source.opaque, source.config != Config.HARDWARE);
    }

    public static Bitmap createBitmap(int[] colors, int offset, int stride, int width, int height, Config config) {
        if (width <= 0 || height <= 0) throw new IllegalArgumentException("width and height must be > 0");
        Bitmap bitmap = createBitmap(width, height, config);
        bitmap.writePixels(colors, offset, stride, 0, 0, width, height);
        return bitmap.asImmutable();
    }

    public static Bitmap createBitmap(int[] colors, int width, int height, Config config) {
        return createBitmap(colors, 0, width, width, height, config);
    }

    /** Scales with nearest-neighbour sampling, or bilinear if filter is set, as Android does. */
    public static Bitmap createScaledBitmap(Bitmap src, int dstWidth, int dstHeight, boolean filter) {
        src.checkRecycled("Can't call createScaledBitmap() on a recycled bitmap");
        if (dstWidth <= 0 || dstHeight <= 0) throw new IllegalArgumentException("width and height must be > 0");
        if (!src.mutable && dstWidth == src.width && dstHeight == src.height) {
            return src;
        }
        int[] out = new int[checkedSize(dstWidth, dstHeight)];
        double sx = (double) src.width / dstWidth;
        double sy = (double) src.height / dstHeight;
        if (!filter) {
            int[] columns = new int[dstWidth];
            for (int x = 0; x < dstWidth; x++) {
                columns[x] = Math.min(src.width - 1, (int) Math.floor((x + 0.5) * sx));
            }
            for (int y = 0; y < dstHeight; y++) {
                int row = Math.min(src.height - 1, (int) Math.floor((y + 0.5) * sy)) * src.width;
                int o = y * dstWidth;
                for (int x = 0; x < dstWidth; x++) {
                    out[o + x] = src.pixels[row + columns[x]];
                }
            }
        } else {
            for (int y = 0; y < dstHeight; y++) {
                double v = Math.max(0, Math.min(src.height - 1, (y + 0.5) * sy - 0.5));
                int y0 = (int) v;
                int y1 = Math.min(src.height - 1, y0 + 1);
                double fy = v - y0;
                for (int x = 0; x < dstWidth; x++) {
                    double u = Math.max(0, Math.min(src.width - 1, (x + 0.5) * sx - 0.5));
                    int x0 = (int) u;
                    int x1 = Math.min(src.width - 1, x0 + 1);
                    double fx = u - x0;
                    out[y * dstWidth + x] = bilinear(
                        src.pixels[y0 * src.width + x0], src.pixels[y0 * src.width + x1],
                        src.pixels[y1 * src.width + x0], src.pixels[y1 * src.width + x1], fx, fy);
                }
            }
        }
        return new Bitmap(dstWidth, dstHeight, out, src.config, src.hasAlpha, src.opaque, src.config != Config.HARDWARE);
    }

    /** Bilinear blend of four colour ints, weighted in premultiplied space. */
    static int bilinear(int c00, int c10, int c01, int c11, double fx, double fy) {
        if (fx == 0 && fy == 0) {
            return c00;
        }
        double w00 = (1 - fx) * (1 - fy);
        double w10 = fx * (1 - fy);
        double w01 = (1 - fx) * fy;
        double w11 = fx * fy;
        double a = (c00 >>> 24) * w00 + (c10 >>> 24) * w10 + (c01 >>> 24) * w01 + (c11 >>> 24) * w11;
        if (a <= 0) {
            return 0;
        }
        double r = premul(c00, 16) * w00 + premul(c10, 16) * w10 + premul(c01, 16) * w01 + premul(c11, 16) * w11;
        double g = premul(c00, 8) * w00 + premul(c10, 8) * w10 + premul(c01, 8) * w01 + premul(c11, 8) * w11;
        double b = premul(c00, 0) * w00 + premul(c10, 0) * w10 + premul(c01, 0) * w01 + premul(c11, 0) * w11;
        int ai = (int) Math.round(a);
        return (ai << 24) | (unpremul(r, a) << 16) | (unpremul(g, a) << 8) | unpremul(b, a);
    }

    private static double premul(int c, int shift) {
        return ((c >> shift) & 0xFF) * (c >>> 24) / 255.0;
    }

    private static int unpremul(double c, double a) {
        return (int) Math.max(0, Math.min(255, Math.round(c * 255.0 / a)));
    }

    static int checkedSize(int width, int height) {
        long size = (long) width * height;
        if (size > Integer.MAX_VALUE - 8) {
            throw new IllegalArgumentException("bitmap too large: " + width + "x" + height);
        }
        return (int) size;
    }

    private Bitmap asImmutable() {
        return new Bitmap(width, height, pixels, config, hasAlpha, opaque, false);
    }

    public Bitmap copy(Config config, boolean isMutable) {
        checkRecycled("Can't copy a recycled bitmap");
        if (config == Config.HARDWARE && isMutable) {
            throw new IllegalArgumentException("Hardware bitmaps are always immutable");
        }
        boolean noAlpha = config == Config.RGB_565;
        Bitmap copy = new Bitmap(width, height, pixels.clone(), config, hasAlpha && !noAlpha, opaque || noAlpha, isMutable);
        if (noAlpha && !hasAlpha) {
            // Pixels whose alpha was being ignored become plainly opaque.
            for (int i = 0; i < copy.pixels.length; i++) {
                copy.pixels[i] |= 0xFF000000;
            }
        }
        copy.normalize(0, 0, width, height);
        return copy;
    }

    // ---- The Config's pixel format ----

    /** A colour as a pixel of this bitmap's Config can hold it. */
    int normalizeColor(int c) {
        if (config == Config.RGB_565) {
            int r = (c >> 19) & 0x1F;
            int g = (c >> 10) & 0x3F;
            int b = (c >> 3) & 0x1F;
            return 0xFF000000 | (((r << 3) | (r >> 2)) << 16) | (((g << 2) | (g >> 4)) << 8) | ((b << 3) | (b >> 2));
        }
        if (config == Config.ALPHA_8) {
            return c & 0xFF000000;
        }
        return c;
    }

    /** Puts the pixels in [left, right) x [top, bottom) into this bitmap's format (RGB_565, ALPHA_8). */
    void normalize(int left, int top, int right, int bottom) {
        if (config != Config.RGB_565 && config != Config.ALPHA_8) {
            return;
        }
        for (int y = Math.max(top, 0); y < Math.min(bottom, height); y++) {
            for (int i = y * width + Math.max(left, 0), end = y * width + Math.min(right, width); i < end; i++) {
                pixels[i] = normalizeColor(pixels[i]);
            }
        }
    }

    // ---- Properties ----

    public int getWidth() {
        return width;
    }

    public int getHeight() {
        return height;
    }

    public Config getConfig() {
        return config;
    }

    public void setConfig(Config config) {
        this.config = config;
    }

    public boolean isMutable() {
        return mutable;
    }

    public boolean isRecycled() {
        return pixels == null;
    }

    public boolean hasAlpha() {
        return hasAlpha;
    }

    public void setHasAlpha(boolean hasAlpha) {
        if (config != Config.RGB_565) {
            this.hasAlpha = hasAlpha;
        }
    }

    public boolean isPremultiplied() {
        return hasAlpha;
    }

    public void setPremultiplied(boolean premultiplied) {}

    public boolean hasMipMap() {
        return false;
    }

    public void setHasMipMap(boolean hasMipMap) {}

    public int getDensity() {
        return density;
    }

    public void setDensity(int density) {
        this.density = density;
    }

    public int getRowBytes() {
        return width * 4;
    }

    public int getByteCount() {
        return width * height * 4;
    }

    public int getAllocationByteCount() {
        return getByteCount();
    }

    public int getGenerationId() {
        return System.identityHashCode(pixels);
    }

    public void prepareToDraw() {}

    public void recycle() {
        pixels = null;
    }

    void checkRecycled(String message) {
        if (pixels == null) {
            throw new IllegalStateException(message);
        }
    }

    private void checkMutable(String what) {
        if (!mutable) {
            throw new IllegalStateException(what);
        }
    }

    // ---- Pixels ----

    public int getPixel(int x, int y) {
        checkRecycled("Can't call getPixel() on a recycled bitmap");
        checkPixel(x, y);
        return pixels[y * width + x];
    }

    public void setPixel(int x, int y, int color) {
        checkRecycled("Can't call setPixel() on a recycled bitmap");
        checkMutable("Can't call setPixel() on an immutable bitmap");
        checkPixel(x, y);
        color = normalizeColor(color);
        pixels[y * width + x] = color;
        if ((color >>> 24) != 255) {
            opaque = false;
        }
    }

    private void checkPixel(int x, int y) {
        if (x < 0 || x >= width) throw new IllegalArgumentException("x must be >= 0 and < bitmap.width()");
        if (y < 0 || y >= height) throw new IllegalArgumentException("y must be >= 0 and < bitmap.height()");
    }

    private void checkArea(int x, int y, int w, int h, int offset, int stride, int[] array) {
        if (x < 0 || y < 0 || w < 0 || h < 0 || x + w > width || y + h > height) {
            throw new IllegalArgumentException("x, y, width and height must lie inside the bitmap");
        }
        if (Math.abs(stride) < w) {
            throw new IllegalArgumentException("abs(stride) must be >= width");
        }
        if (w == 0 || h == 0) {
            return;
        }
        long last = offset + (long) (h - 1) * stride;
        if (offset < 0 || offset + w > array.length || last < 0 || last + w > array.length) {
            throw new ArrayIndexOutOfBoundsException();
        }
    }

    public void getPixels(int[] pixels, int offset, int stride, int x, int y, int width, int height) {
        checkRecycled("Can't call getPixels() on a recycled bitmap");
        checkArea(x, y, width, height, offset, stride, pixels);
        for (int row = 0; row < height; row++) {
            System.arraycopy(this.pixels, (y + row) * this.width + x, pixels, offset + row * stride, width);
        }
    }

    public void setPixels(int[] pixels, int offset, int stride, int x, int y, int width, int height) {
        checkRecycled("Can't call setPixels() on a recycled bitmap");
        checkMutable("Can't call setPixels() on an immutable bitmap");
        writePixels(pixels, offset, stride, x, y, width, height);
    }

    private void writePixels(int[] colors, int offset, int stride, int x, int y, int w, int h) {
        checkArea(x, y, w, h, offset, stride, colors);
        for (int row = 0; row < h; row++) {
            System.arraycopy(colors, offset + row * stride, pixels, (y + row) * width + x, w);
        }
        normalize(x, y, x + w, y + h);
        opaque = config == Config.RGB_565;
    }

    public void eraseColor(int color) {
        checkRecycled("Can't erase a recycled bitmap");
        checkMutable("cannot erase immutable bitmaps");
        color = normalizeColor(color);
        Arrays.fill(pixels, color);
        opaque = (color >>> 24) == 255;
    }

    public boolean sameAs(Bitmap other) {
        if (this == other) return true;
        if (other == null || pixels == null || other.pixels == null) return false;
        return width == other.width && height == other.height && Arrays.equals(pixels, other.pixels);
    }

    // ---- Compressing ----

    /**
     * Writes the bitmap as JPEG or PNG. iOS has no WebP encoder, so WEBP and WEBP_LOSSLESS are written
     * as PNG (lossless) and WEBP_LOSSY as JPEG; image decoders tell the format from the bytes.
     */
    public boolean compress(CompressFormat format, int quality, OutputStream stream) {
        checkRecycled("Can't compress a recycled bitmap");
        if (stream == null) throw new NullPointerException();
        if (quality < 0 || quality > 100) throw new IllegalArgumentException("quality must be 0..100");
        int nativeFormat = (format == CompressFormat.JPEG || format == CompressFormat.WEBP_LOSSY)
            ? Natives.FORMAT_JPEG : Natives.FORMAT_PNG;
        int[] data = pixels;
        if (!hasAlpha && !opaque) {
            // setHasAlpha(false): the stored alpha is ignored, so the picture is written opaque.
            data = pixels.clone();
            for (int i = 0; i < data.length; i++) {
                data[i] |= 0xFF000000;
            }
        }
        byte[] bytes = Natives.encodeImage(data, width, height, hasAlpha && !opaque, nativeFormat, quality);
        if (bytes == null) {
            return false;
        }
        try {
            stream.write(bytes);
            return true;
        } catch (IOException e) {
            return false;
        }
    }
}
