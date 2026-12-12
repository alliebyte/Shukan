// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.graphics.BitmapFactory on the native backend (ImageIO). Returns null for bytes that
// are not an image, as Android does. Supported options: inJustDecodeBounds, inSampleSize (rounded
// down to a power of two), inMutable, inPreferredConfig (RGB_565 for opaque images and ALPHA_8; any
// other gives ARGB_8888), and the out* fields.
package android.graphics;

import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import shukan.host.natives.Natives;

public class BitmapFactory {
    public static class Options {
        public Bitmap inBitmap;
        public boolean inMutable;
        public boolean inJustDecodeBounds;
        public int inSampleSize;
        public Bitmap.Config inPreferredConfig = Bitmap.Config.ARGB_8888;
        public boolean inPremultiplied = true;
        public boolean inDither;
        public int inDensity;
        public int inTargetDensity;
        public int inScreenDensity;
        public boolean inScaled = true;
        public boolean inPurgeable;
        public boolean inInputShareable;
        public boolean inPreferQualityOverSpeed;
        public byte[] inTempStorage;
        public int outWidth;
        public int outHeight;
        public String outMimeType;
        public Bitmap.Config outConfig;
        public boolean mCancel;

        public Options() {}

        public void requestCancelDecode() {
            mCancel = true;
        }
    }

    public BitmapFactory() {}

    public static Bitmap decodeByteArray(byte[] data, int offset, int length, Options opts) {
        if ((offset | length) < 0 || data.length < offset + length) {
            throw new ArrayIndexOutOfBoundsException();
        }
        int sampleSize = 1;
        boolean boundsOnly = false;
        if (opts != null) {
            boundsOnly = opts.inJustDecodeBounds;
            if (opts.inSampleSize > 1) {
                sampleSize = Integer.highestOneBit(opts.inSampleSize);
            }
            opts.outWidth = -1;
            opts.outHeight = -1;
            opts.outMimeType = null;
            opts.outConfig = null;
        }
        int[] info = new int[Natives.INFO_COUNT];
        int[] pixels = Natives.decodeImage(data, offset, length, sampleSize, boundsOnly, info);
        int width = info[Natives.INFO_WIDTH];
        int height = info[Natives.INFO_HEIGHT];
        if (opts != null && width > 0) {
            opts.outWidth = width;
            opts.outHeight = height;
            opts.outMimeType = mimeType(info[Natives.INFO_TYPE]);
            opts.outConfig = Bitmap.Config.ARGB_8888;
        }
        if (pixels == null || boundsOnly) {
            return null;
        }
        Bitmap.Config config = Bitmap.Config.ARGB_8888;
        boolean mutable = false;
        boolean hasAlpha = info[Natives.INFO_HAS_ALPHA] != 0;
        if (opts != null) {
            mutable = opts.inMutable;
            // As on Android, RGB_565 is used only for opaque images; ALPHA_8 keeps the alpha.
            if (opts.inPreferredConfig == Bitmap.Config.RGB_565 && !hasAlpha
                || opts.inPreferredConfig == Bitmap.Config.ALPHA_8) {
                config = opts.inPreferredConfig;
            }
            opts.outConfig = config;
        }
        Bitmap bitmap = new Bitmap(width, height, pixels, config, hasAlpha && config != Bitmap.Config.RGB_565,
            info[Natives.INFO_OPAQUE] != 0, mutable);
        bitmap.normalize(0, 0, width, height);
        return bitmap;
    }

    public static Bitmap decodeByteArray(byte[] data, int offset, int length) {
        return decodeByteArray(data, offset, length, null);
    }

    public static Bitmap decodeStream(InputStream is, Rect outPadding, Options opts) {
        if (is == null) {
            return null;
        }
        byte[] data;
        try {
            data = is.readAllBytes();
        } catch (IOException e) {
            return null;
        }
        if (outPadding != null) {
            outPadding.set(-1, -1, -1, -1);
        }
        return decodeByteArray(data, 0, data.length, opts);
    }

    public static Bitmap decodeStream(InputStream is) {
        return decodeStream(is, null, null);
    }

    public static Bitmap decodeFile(String pathName, Options opts) {
        try (InputStream stream = new FileInputStream(pathName)) {
            return decodeStream(stream, null, opts);
        } catch (IOException e) {
            return null;
        }
    }

    public static Bitmap decodeFile(String pathName) {
        return decodeFile(pathName, null);
    }

    private static String mimeType(int type) {
        switch (type) {
            case Natives.TYPE_JPEG: return "image/jpeg";
            case Natives.TYPE_PNG: return "image/png";
            case Natives.TYPE_WEBP: return "image/webp";
            case Natives.TYPE_GIF: return "image/gif";
            case Natives.TYPE_HEIF: return "image/heif";
            case Natives.TYPE_BMP: return "image/bmp";
            case Natives.TYPE_AVIF: return "image/avif";
            default: return null;
        }
    }
}
