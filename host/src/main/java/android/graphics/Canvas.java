// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.graphics.Canvas drawing into a Bitmap's pixel array, in Java.
//
// What it does, and how it matches Android (Skia):
// - a transform (translate, scale, rotate, skew, save/restore) and a clip: a device rectangle, plus a
//   per-pixel mask once a rectangle is clipped under a rotation or skew;
// - drawBitmap samples the source at each destination pixel's centre (nearest neighbour, which is
//   what Skia does for unfiltered draws; bilinear, in premultiplied colour, when the paint has
//   FILTER_BITMAP_FLAG). With no rotation or scaling and whole-pixel offsets that is an exact copy,
//   done row by row with System.arraycopy, so descrambled pages come out pixel for pixel as on
//   Android; quarter turns and mirroring are exact too;
// - blending is source-over, in unpremultiplied ints (exact for opaque pixels); a source without
//   alpha (RGB_565, or setHasAlpha(false)) counts as opaque, and drawing into an RGB_565 or ALPHA_8
//   bitmap keeps its pixels in that format;
// - drawColor, drawRect (fill and stroke, with the transform) and drawText (native backend).
package android.graphics;

import java.util.ArrayList;
import shukan.host.natives.Natives;

public class Canvas {
    public static final int ALL_SAVE_FLAG = 0x1F;

    private Bitmap bitmap;
    /** x' = m[0]*x + m[1]*y + m[2]; y' = m[3]*x + m[4]*y + m[5] (Android's MSCALE_X, MSKEW_X, MTRANS_X, ...). */
    private double[] m = {1, 0, 0, 0, 1, 0};
    private int clipLeft;
    private int clipTop;
    private int clipRight;
    private int clipBottom;
    /** Null, or one byte per bitmap pixel (row by row): 0 outside the clip. Never changed once made. */
    private byte[] clipMask;
    private final ArrayList<Object[]> saved = new ArrayList<>();
    private int density;

    public Canvas() {}

    public Canvas(Bitmap bitmap) {
        setBitmap(bitmap);
    }

    public void setBitmap(Bitmap bitmap) {
        if (bitmap != null) {
            if (!bitmap.isMutable()) {
                throw new IllegalStateException("Immutable bitmap passed to Canvas constructor");
            }
            bitmap.checkRecycled("Canvas: trying to use a recycled bitmap " + bitmap);
        }
        this.bitmap = bitmap;
        m = new double[] {1, 0, 0, 0, 1, 0};
        saved.clear();
        clipLeft = 0;
        clipTop = 0;
        clipRight = bitmap == null ? 0 : bitmap.width;
        clipBottom = bitmap == null ? 0 : bitmap.height;
        clipMask = null;
    }

    public boolean isHardwareAccelerated() {
        return false;
    }

    public boolean isOpaque() {
        return bitmap != null && !bitmap.hasAlpha();
    }

    public int getWidth() {
        return bitmap == null ? 0 : bitmap.width;
    }

    public int getHeight() {
        return bitmap == null ? 0 : bitmap.height;
    }

    public int getDensity() {
        return density;
    }

    public void setDensity(int density) {
        this.density = density;
    }

    // ---- State ----

    public int save() {
        int count = getSaveCount();
        saved.add(new Object[] {m.clone(), new int[] {clipLeft, clipTop, clipRight, clipBottom}, clipMask});
        return count;
    }

    public int save(int saveFlags) {
        return save();
    }

    public int saveLayer(RectF bounds, Paint paint) {
        return save();
    }

    public int saveLayer(float left, float top, float right, float bottom, Paint paint) {
        return save();
    }

    public void restore() {
        if (saved.isEmpty()) {
            throw new IllegalStateException("Underflow in restore - more restores than saves");
        }
        Object[] state = saved.remove(saved.size() - 1);
        m = (double[]) state[0];
        int[] clip = (int[]) state[1];
        clipLeft = clip[0];
        clipTop = clip[1];
        clipRight = clip[2];
        clipBottom = clip[3];
        clipMask = (byte[]) state[2];
    }

    public int getSaveCount() {
        return saved.size() + 1;
    }

    public void restoreToCount(int saveCount) {
        if (saveCount < 1) {
            throw new IllegalArgumentException("Underflow in restoreToCount - more restores than saves");
        }
        while (getSaveCount() > saveCount) {
            restore();
        }
    }

    // ---- Transform ----

    public void translate(float dx, float dy) {
        if (dx == 0 && dy == 0) return;
        m[2] += m[0] * dx + m[1] * dy;
        m[5] += m[3] * dx + m[4] * dy;
    }

    public void scale(float sx, float sy) {
        if (sx == 1 && sy == 1) return;
        m[0] *= sx;
        m[3] *= sx;
        m[1] *= sy;
        m[4] *= sy;
    }

    public final void scale(float sx, float sy, float px, float py) {
        if (sx == 1 && sy == 1) return;
        translate(px, py);
        scale(sx, sy);
        translate(-px, -py);
    }

    public void rotate(float degrees) {
        if (degrees == 0) return;
        double radians = Math.toRadians(degrees);
        double sin = snap(Math.sin(radians));
        double cos = snap(Math.cos(radians));
        double a = m[0], b = m[1], d = m[3], e = m[4];
        m[0] = a * cos + b * sin;
        m[1] = -a * sin + b * cos;
        m[3] = d * cos + e * sin;
        m[4] = -d * sin + e * cos;
    }

    public final void rotate(float degrees, float px, float py) {
        if (degrees == 0) return;
        translate(px, py);
        rotate(degrees);
        translate(-px, -py);
    }

    public void skew(float sx, float sy) {
        if (sx == 0 && sy == 0) return;
        double a = m[0], b = m[1], d = m[3], e = m[4];
        m[0] = a + b * sy;
        m[1] = a * sx + b;
        m[3] = d + e * sy;
        m[4] = d * sx + e;
    }

    /** Skia snaps sines and cosines that are nearly zero, so quarter turns are exact. */
    private static double snap(double v) {
        return Math.abs(v) < 1.0 / (1 << 12) ? 0.0 : v;
    }

    // ---- Clip ----

    public boolean clipRect(float left, float top, float right, float bottom) {
        if (!(left < right && top < bottom)) {
            // An empty (or inverted) rectangle leaves nothing to draw on, as on Android.
            clipLeft = clipTop = clipRight = clipBottom = 0;
            clipMask = null;
            return false;
        }
        double[] box = deviceBounds(left, top, right, bottom);
        // A pixel is inside when its centre is.
        int l = (int) Math.ceil(box[0] - 0.5);
        int t = (int) Math.ceil(box[1] - 0.5);
        int r = (int) Math.ceil(box[2] - 0.5);
        int b = (int) Math.ceil(box[3] - 0.5);
        clipLeft = Math.max(clipLeft, l);
        clipTop = Math.max(clipTop, t);
        clipRight = Math.min(clipRight, r);
        clipBottom = Math.min(clipBottom, b);
        if (clipLeft >= clipRight || clipTop >= clipBottom) {
            clipLeft = clipTop = clipRight = clipBottom = 0;
            clipMask = null;
            return false;
        }
        if (!axisAligned()) {
            // The rectangle is turned or slanted on the device: keep exactly the pixels whose centres are inside it.
            double det = m[0] * m[4] - m[1] * m[3];
            int w = bitmap == null ? 0 : bitmap.width;
            byte[] mask = new byte[w * (bitmap == null ? 0 : bitmap.height)];
            boolean any = false;
            for (int y = clipTop; y < clipBottom; y++) {
                double Y = y + 0.5 - m[5];
                for (int x = clipLeft; x < clipRight; x++) {
                    double X = x + 0.5 - m[2];
                    double u = (m[4] * X - m[1] * Y) / det;
                    double v = (-m[3] * X + m[0] * Y) / det;
                    int i = y * w + x;
                    if (u >= left && u < right && v >= top && v < bottom && (clipMask == null || clipMask[i] != 0)) {
                        mask[i] = 1;
                        any = true;
                    }
                }
            }
            clipMask = mask;
            return any;
        }
        return true;
    }

    /** The transform keeps rectangles rectangles (no rotation other than quarter turns, no skew). */
    private boolean axisAligned() {
        return (m[1] == 0 && m[3] == 0) || (m[0] == 0 && m[4] == 0);
    }

    private boolean inClip(int index) {
        return clipMask == null || clipMask[index] != 0;
    }

    public boolean clipRect(int left, int top, int right, int bottom) {
        return clipRect((float) left, (float) top, (float) right, (float) bottom);
    }

    public boolean clipRect(Rect rect) {
        return clipRect((float) rect.left, (float) rect.top, (float) rect.right, (float) rect.bottom);
    }

    public boolean clipRect(RectF rect) {
        return clipRect(rect.left, rect.top, rect.right, rect.bottom);
    }

    public boolean getClipBounds(Rect bounds) {
        // In local coordinates only when there is no rotation; good enough for the bounds check extensions do.
        double det = m[0] * m[4] - m[1] * m[3];
        if (bounds != null) {
            if (det == 0) {
                bounds.setEmpty();
            } else {
                double[] box = inverseBounds(clipLeft, clipTop, clipRight, clipBottom, det);
                bounds.set((int) Math.floor(box[0]), (int) Math.floor(box[1]), (int) Math.ceil(box[2]), (int) Math.ceil(box[3]));
            }
        }
        return clipLeft < clipRight && clipTop < clipBottom;
    }

    public final Rect getClipBounds() {
        Rect r = new Rect();
        getClipBounds(r);
        return r;
    }

    private double[] deviceBounds(double left, double top, double right, double bottom) {
        double[] xs = {left, right, right, left};
        double[] ys = {top, top, bottom, bottom};
        double minX = Double.MAX_VALUE, minY = Double.MAX_VALUE, maxX = -Double.MAX_VALUE, maxY = -Double.MAX_VALUE;
        for (int i = 0; i < 4; i++) {
            double x = m[0] * xs[i] + m[1] * ys[i] + m[2];
            double y = m[3] * xs[i] + m[4] * ys[i] + m[5];
            minX = Math.min(minX, x);
            maxX = Math.max(maxX, x);
            minY = Math.min(minY, y);
            maxY = Math.max(maxY, y);
        }
        return new double[] {minX, minY, maxX, maxY};
    }

    private double[] inverseBounds(double left, double top, double right, double bottom, double det) {
        double[] xs = {left, right, right, left};
        double[] ys = {top, top, bottom, bottom};
        double minX = Double.MAX_VALUE, minY = Double.MAX_VALUE, maxX = -Double.MAX_VALUE, maxY = -Double.MAX_VALUE;
        for (int i = 0; i < 4; i++) {
            double X = xs[i] - m[2], Y = ys[i] - m[5];
            double x = (m[4] * X - m[1] * Y) / det;
            double y = (-m[3] * X + m[0] * Y) / det;
            minX = Math.min(minX, x);
            maxX = Math.max(maxX, x);
            minY = Math.min(minY, y);
            maxY = Math.max(maxY, y);
        }
        return new double[] {minX, minY, maxX, maxY};
    }

    // ---- Blending ----

    /** Source-over of a colour int onto another, with an extra alpha (0..255) for the source. */
    static int blend(int src, int dst, int extraAlpha) {
        int sa = src >>> 24;
        if (extraAlpha != 255) {
            sa = (sa * extraAlpha + 127) / 255;
        }
        if (sa == 255) return src;
        if (sa == 0) return dst;
        int da = dst >>> 24;
        if (da == 0) return (sa << 24) | (src & 0xFFFFFF);
        int dw = da * (255 - sa); // destination weight, scaled by 255
        int oa255 = sa * 255 + dw; // output alpha, scaled by 255
        int oa = (oa255 + 127) / 255;
        int r = (((src >> 16) & 0xFF) * sa * 255 + ((dst >> 16) & 0xFF) * dw + oa255 / 2) / oa255;
        int g = (((src >> 8) & 0xFF) * sa * 255 + ((dst >> 8) & 0xFF) * dw + oa255 / 2) / oa255;
        int b = ((src & 0xFF) * sa * 255 + (dst & 0xFF) * dw + oa255 / 2) / oa255;
        return (oa << 24) | (r << 16) | (g << 8) | b;
    }

    private int[] target() {
        if (bitmap == null) {
            throw new IllegalStateException("Canvas has no bitmap");
        }
        bitmap.checkRecycled("Canvas: trying to use a recycled bitmap " + bitmap);
        return bitmap.pixels;
    }

    /** Puts pixels drawn in device rows top..bottom back into the bitmap's format (RGB_565, ALPHA_8). */
    private void finish(int top, int bottom) {
        bitmap.normalize(clipLeft, Math.max(top, clipTop), clipRight, Math.min(bottom, clipBottom));
    }

    // ---- Colours and rectangles ----

    public void drawColor(int color) {
        int[] px = target();
        int w = bitmap.width;
        if ((color >>> 24) == 255 && clipMask == null) {
            for (int y = clipTop; y < clipBottom; y++) {
                java.util.Arrays.fill(px, y * w + clipLeft, y * w + clipRight, color);
            }
            if (clipLeft == 0 && clipTop == 0 && clipRight == w && clipBottom == bitmap.height) {
                bitmap.opaque = true;
            }
        } else if ((color >>> 24) != 0) {
            for (int y = clipTop; y < clipBottom; y++) {
                for (int i = y * w + clipLeft, end = y * w + clipRight; i < end; i++) {
                    if (inClip(i)) {
                        px[i] = blend(color, px[i], 255);
                    }
                }
            }
        }
        finish(clipTop, clipBottom);
    }

    public void drawARGB(int a, int r, int g, int b) {
        drawColor((a << 24) | (r << 16) | (g << 8) | b);
    }

    public void drawRGB(int r, int g, int b) {
        drawColor(0xFF000000 | (r << 16) | (g << 8) | b);
    }

    public void drawPaint(Paint paint) {
        drawColor(paint.getColor());
    }

    public void drawRect(float left, float top, float right, float bottom, Paint paint) {
        Paint.Style style = paint.getStyle();
        if (style != Paint.Style.STROKE) {
            fillRect(left, top, right, bottom, paint.getColor());
        }
        if (style != Paint.Style.FILL) {
            float h = Math.max(paint.getStrokeWidth(), 1f) / 2;
            fillRect(left - h, top - h, right + h, top + h, paint.getColor());
            fillRect(left - h, bottom - h, right + h, bottom + h, paint.getColor());
            fillRect(left - h, top + h, left + h, bottom - h, paint.getColor());
            fillRect(right - h, top + h, right + h, bottom - h, paint.getColor());
        }
    }

    public void drawRect(Rect r, Paint paint) {
        drawRect(r.left, r.top, r.right, r.bottom, paint);
    }

    public void drawRect(RectF r, Paint paint) {
        drawRect(r.left, r.top, r.right, r.bottom, paint);
    }

    private void fillRect(double left, double top, double right, double bottom, int color) {
        if (left >= right || top >= bottom || (color >>> 24) == 0) return;
        int[] px = target();
        double det = m[0] * m[4] - m[1] * m[3];
        if (det == 0) return;
        double[] box = deviceBounds(left, top, right, bottom);
        int x0 = Math.max(clipLeft, (int) Math.floor(box[0]));
        int y0 = Math.max(clipTop, (int) Math.floor(box[1]));
        int x1 = Math.min(clipRight, (int) Math.ceil(box[2]));
        int y1 = Math.min(clipBottom, (int) Math.ceil(box[3]));
        int w = bitmap.width;
        for (int y = y0; y < y1; y++) {
            double Y = y + 0.5 - m[5];
            for (int x = x0; x < x1; x++) {
                double X = x + 0.5 - m[2];
                double u = (m[4] * X - m[1] * Y) / det;
                double v = (-m[3] * X + m[0] * Y) / det;
                if (u >= left && u < right && v >= top && v < bottom && inClip(y * w + x)) {
                    px[y * w + x] = blend(color, px[y * w + x], 255);
                }
            }
        }
        finish(y0, y1);
    }

    // ---- Bitmaps ----

    public void drawBitmap(Bitmap bitmap, float left, float top, Paint paint) {
        drawImage(bitmap, 0, 0, bitmap.getWidth(), bitmap.getHeight(),
            left, top, (double) left + bitmap.getWidth(), (double) top + bitmap.getHeight(), paint);
    }

    public void drawBitmap(Bitmap bitmap, Rect src, Rect dst, Paint paint) {
        if (dst == null) throw new NullPointerException();
        drawBitmap(bitmap, src, dst.left, dst.top, dst.right, dst.bottom, paint);
    }

    public void drawBitmap(Bitmap bitmap, Rect src, RectF dst, Paint paint) {
        if (dst == null) throw new NullPointerException();
        drawBitmap(bitmap, src, dst.left, dst.top, dst.right, dst.bottom, paint);
    }

    private void drawBitmap(Bitmap bitmap, Rect src, double dl, double dt, double dr, double db, Paint paint) {
        if (src == null) {
            drawImage(bitmap, 0, 0, bitmap.getWidth(), bitmap.getHeight(), dl, dt, dr, db, paint);
        } else {
            drawImage(bitmap, src.left, src.top, src.right, src.bottom, dl, dt, dr, db, paint);
        }
    }

    private void drawImage(Bitmap source, int sl, int st, int sr, int sb,
                           double dl, double dt, double dr, double db, Paint paint) {
        source.checkRecycled("Canvas: trying to use a recycled bitmap " + source);
        int[] dst = target();
        if (sl >= sr || st >= sb || dl >= dr || dt >= db) return;
        int alpha = paint == null ? 255 : paint.getAlpha();
        if (alpha == 0) return;
        int[] srcPx = source.pixels;
        int sw = source.width;
        int shh = source.height;
        int dw = bitmap.width;
        // A source without alpha is drawn as opaque whatever its stored alpha says.
        boolean noAlpha = !source.hasAlpha();
        boolean opaqueSource = source.opaque || noAlpha;
        boolean copyRows = source.opaque && alpha == 255 && clipMask == null;
        boolean filter = paint != null && paint.isFilterBitmap();

        // Source -> device: first the source rectangle onto the destination one, then the canvas transform.
        double kx = (dr - dl) / (sr - sl);
        double ky = (db - dt) / (sb - st);
        double ox = dl - sl * kx;
        double oy = dt - st * ky;
        double a = m[0] * kx, b = m[1] * ky, c = m[0] * ox + m[1] * oy + m[2];
        double d = m[3] * kx, e = m[4] * ky, f = m[3] * ox + m[4] * oy + m[5];

        if (a == 1 && e == 1 && b == 0 && d == 0 && c == Math.rint(c) && f == Math.rint(f)) {
            // Plain whole-pixel offset: an exact copy, row by row.
            int tx = (int) c;
            int ty = (int) f;
            int left = Math.max(Math.max(sl, 0) + tx, clipLeft);
            int top = Math.max(Math.max(st, 0) + ty, clipTop);
            int right = Math.min(Math.min(sr, sw) + tx, clipRight);
            int bottom = Math.min(Math.min(sb, shh) + ty, clipBottom);
            int width = right - left;
            if (width <= 0 || top >= bottom) return;
            for (int y = top; y < bottom; y++) {
                int s = (y - ty) * sw + (left - tx);
                int o = y * dw + left;
                if (copyRows) {
                    System.arraycopy(srcPx, s, dst, o, width);
                } else {
                    for (int i = 0; i < width; i++) {
                        if (inClip(o + i)) {
                            int px = noAlpha ? srcPx[s + i] | 0xFF000000 : srcPx[s + i];
                            dst[o + i] = blend(px, dst[o + i], alpha);
                        }
                    }
                }
            }
            markDrawn(opaqueSource && alpha == 255, top, bottom);
            return;
        }

        double det = a * e - b * d;
        if (det == 0) return;
        double[] xs = {sl, sr, sr, sl};
        double[] ys = {st, st, sb, sb};
        double minX = Double.MAX_VALUE, minY = Double.MAX_VALUE, maxX = -Double.MAX_VALUE, maxY = -Double.MAX_VALUE;
        for (int i = 0; i < 4; i++) {
            double x = a * xs[i] + b * ys[i] + c;
            double y = d * xs[i] + e * ys[i] + f;
            minX = Math.min(minX, x);
            maxX = Math.max(maxX, x);
            minY = Math.min(minY, y);
            maxY = Math.max(maxY, y);
        }
        int x0 = Math.max(clipLeft, (int) Math.floor(minX));
        int y0 = Math.max(clipTop, (int) Math.floor(minY));
        int x1 = Math.min(clipRight, (int) Math.ceil(maxX));
        int y1 = Math.min(clipBottom, (int) Math.ceil(maxY));
        int ul = Math.max(sl, 0), ut = Math.max(st, 0), ur = Math.min(sr, sw), ub = Math.min(sb, shh);
        double ia = e / det, ib = -b / det, id = -d / det, ie = a / det;
        for (int y = y0; y < y1; y++) {
            double Y = y + 0.5 - f;
            double X0 = x0 + 0.5 - c;
            double u = ia * X0 + ib * Y;
            double v = id * X0 + ie * Y;
            for (int x = x0; x < x1; x++, u += ia, v += id) {
                // Round away tiny errors from the stepping, so centres that land on pixel edges stay exact.
                double uu = Math.rint(u * 1e9) / 1e9;
                double vv = Math.rint(v * 1e9) / 1e9;
                if (uu < ul || uu >= ur || vv < ut || vv >= ub) continue;
                int o = y * dw + x;
                if (!inClip(o)) continue;
                int px;
                if (filter) {
                    // Bilinear around (uu - 0.5, vv - 0.5), kept inside the source rectangle.
                    double fu = Math.max(ul, Math.min(ur - 1, uu - 0.5));
                    double fv = Math.max(ut, Math.min(ub - 1, vv - 0.5));
                    int sx0 = (int) Math.floor(fu);
                    int sy0 = (int) Math.floor(fv);
                    int sx1 = Math.min(sx0 + 1, ur - 1);
                    int sy1 = Math.min(sy0 + 1, ub - 1);
                    px = Bitmap.bilinear(srcPx[sy0 * sw + sx0], srcPx[sy0 * sw + sx1], srcPx[sy1 * sw + sx0],
                        srcPx[sy1 * sw + sx1], fu - sx0, fv - sy0);
                } else {
                    px = srcPx[(int) Math.floor(vv) * sw + (int) Math.floor(uu)];
                }
                if (noAlpha) {
                    px |= 0xFF000000;
                }
                dst[o] = (alpha == 255 && (px >>> 24) == 255) ? px : blend(px, dst[o], alpha);
            }
        }
        markDrawn(opaqueSource && alpha == 255, y0, y1);
    }

    /**
     * After drawing rows top..bottom. Source-over keeps an opaque bitmap opaque, so `opaque` only needs
     * keeping when it was false; it stays false (it may be false when unsure).
     */
    private void markDrawn(boolean opaqueDraw, int top, int bottom) {
        finish(top, bottom);
    }

    // ---- Text (native backend) ----

    public void drawText(String text, float x, float y, Paint paint) {
        if (text == null || text.isEmpty()) return;
        int[] px = target();
        int color = paint.getColor();
        if ((color >>> 24) == 0) return;
        float[] metrics = paint.measure(text);
        float width = metrics[0];
        if (paint.getTextAlign() == Paint.Align.CENTER) {
            x -= width / 2;
        } else if (paint.getTextAlign() == Paint.Align.RIGHT) {
            x -= width;
        }
        double pad = 2 + Math.max(paint.getStrokeWidth(), 0)
            + paint.getTextSize() * (0.25 + Math.abs(paint.getTextSkewX()));
        double[] box = deviceBounds(x - pad, y + Math.min(metrics[4], metrics[1]) - pad,
            x + width + pad, y + Math.max(metrics[5], metrics[2]) + pad);
        int l = Math.max(clipLeft, (int) Math.floor(box[0]));
        int t = Math.max(clipTop, (int) Math.floor(box[1]));
        int r = Math.min(clipRight, (int) Math.ceil(box[2]));
        int b = Math.min(clipBottom, (int) Math.ceil(box[3]));
        if (l >= r || t >= b) return;
        Typeface font = paint.font();
        float[] matrix = {(float) m[0], (float) m[1], (float) m[2], (float) m[3], (float) m[4], (float) m[5]};
        int w = bitmap.width;
        int[] before = null;
        if (clipMask != null) {
            // The native side clips to the rectangle only; put back what falls outside the mask.
            before = new int[(r - l) * (b - t)];
            for (int row = t; row < b; row++) {
                System.arraycopy(px, row * w + l, before, (row - t) * (r - l), r - l);
            }
        }
        Natives.textDraw(px, w, l, t, r, b, text, font.family, font.file, font.style,
            paint.getTextSize(), paint.getTextScaleX(), paint.getTextSkewX(), paint.getLetterSpacing(), color,
            paint.getStyle().nativeInt, paint.getStrokeWidth(), paint.getStrokeJoin().nativeInt, paint.isAntiAlias(),
            x, y, matrix);
        if (before != null) {
            for (int row = t; row < b; row++) {
                for (int col = l; col < r; col++) {
                    if (clipMask[row * w + col] == 0) {
                        px[row * w + col] = before[(row - t) * (r - l) + (col - l)];
                    }
                }
            }
        }
        markDrawn((color >>> 24) == 255, t, b);
    }

    public void drawText(String text, int start, int end, float x, float y, Paint paint) {
        drawText(text.substring(start, end), x, y, paint);
    }

    public void drawText(CharSequence text, int start, int end, float x, float y, Paint paint) {
        drawText(text.subSequence(start, end).toString(), x, y, paint);
    }

    public void drawText(char[] text, int index, int count, float x, float y, Paint paint) {
        drawText(new String(text, index, count), x, y, paint);
    }
}
