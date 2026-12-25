//
//  ShukanImages.c
//  Shukan
//
//  Image decoding and encoding for the android.graphics stand-ins, on ImageIO and CoreGraphics.
//  Pixels cross to Java as int arrays of Android colour ints (0xAARRGGBB, alpha not premultiplied),
//  the format of Bitmap.getPixels; all the drawing (Canvas) is done in Java on those arrays, so
//  copies are exact and the same on every VM. Only decoding and encoding happen here.
//

#include "ShukanNatives.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* What decodeImage writes into its `info` array (shukan.host.natives.Natives keeps the same numbers). */
enum {
	INFO_WIDTH = 0,
	INFO_HEIGHT = 1,
	INFO_HAS_ALPHA = 2,   /* the image has an alpha channel */
	INFO_OPAQUE = 3,      /* every decoded pixel has alpha 255 */
	INFO_TYPE = 4,        /* see the TYPE_ values */
	INFO_COUNT = 5,
};

enum {
	TYPE_UNKNOWN = 0,
	TYPE_JPEG = 1,
	TYPE_PNG = 2,
	TYPE_WEBP = 3,
	TYPE_GIF = 4,
	TYPE_HEIF = 5,
	TYPE_BMP = 6,
	TYPE_AVIF = 7,
};

/* Formats encodeImage writes. */
enum {
	FORMAT_JPEG = 0,
	FORMAT_PNG = 1,
};

/* Images larger than this many pixels are refused. The int array alone is then 256 MB, half of the
 * VM's heap (-Xmx512m in ShukanJava.c), which leaves room for the one copy a descrambler makes. */
#define MAX_PIXELS (64 * 1024 * 1024)

static int typeOf(CGImageSourceRef source)
{
	CFStringRef type = CGImageSourceGetType(source);
	static const struct {
		const char *uti;
		int type;
	} known[] = {
		{ "public.jpeg", TYPE_JPEG },
		{ "public.png", TYPE_PNG },
		{ "org.webmproject.webp", TYPE_WEBP },
		{ "com.compuserve.gif", TYPE_GIF },
		{ "public.heic", TYPE_HEIF },
		{ "public.heif", TYPE_HEIF },
		{ "com.microsoft.bmp", TYPE_BMP },
		{ "public.avif", TYPE_AVIF },
	};
	char name[64];
	size_t i;

	if ((NULL == type) || !CFStringGetCString(type, name, sizeof(name), kCFStringEncodingUTF8)) {
		return TYPE_UNKNOWN;
	}
	for (i = 0; i < sizeof(known) / sizeof(known[0]); i++) {
		if (0 == strcmp(name, known[i].uti)) {
			return known[i].type;
		}
	}
	return TYPE_UNKNOWN;
}

/// The colour space to decode into. An RGB image is drawn in its own colour space, so its pixel
/// values come out unchanged (no colour management); anything else (grey, CMYK, palette without an
/// RGB base) is converted to sRGB, as Android does.
static CGColorSpaceRef decodingColorSpace(CGImageRef image)
{
	CGColorSpaceRef space = CGImageGetColorSpace(image);

	if ((NULL != space) && (kCGColorSpaceModelIndexed == CGColorSpaceGetModel(space))) {
		space = CGColorSpaceGetBaseColorSpace(space);
	}
	if ((NULL != space) && (kCGColorSpaceModelRGB == CGColorSpaceGetModel(space))) {
		return CGColorSpaceRetain(space);
	}
	return CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
}

static int hasAlphaChannel(CGImageRef image)
{
	switch (CGImageGetAlphaInfo(image)) {
	case kCGImageAlphaNone:
	case kCGImageAlphaNoneSkipFirst:
	case kCGImageAlphaNoneSkipLast:
		return 0;
	default:
		return 1;
	}
}

/// Draws `image` into a premultiplied 32-bit buffer of width x height (scaling if they differ).
/// On a little-endian machine each pixel read as a uint32_t is 0xAARRGGBB. Returns NULL on failure.
static uint32_t *drawPixels(CGImageRef image, size_t width, size_t height)
{
	CGColorSpaceRef space = decodingColorSpace(image);
	uint32_t *pixels = calloc(width * height, sizeof(uint32_t));
	CGContextRef context = NULL;

	if ((NULL != pixels) && (NULL != space)) {
		context = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space,
		                                kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
		if (NULL == context) {
			/* Some RGB spaces cannot back a bitmap context; fall back to sRGB. */
			CGColorSpaceRelease(space);
			space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
			context = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space,
			                                kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
		}
	}
	if (NULL == context) {
		free(pixels);
		pixels = NULL;
	} else {
		int scaled = (width != CGImageGetWidth(image)) || (height != CGImageGetHeight(image));

		CGContextSetBlendMode(context, kCGBlendModeCopy);
		CGContextSetInterpolationQuality(context, scaled ? kCGInterpolationHigh : kCGInterpolationNone);
		CGContextDrawImage(context, CGRectMake(0, 0, (CGFloat)width, (CGFloat)height), image);
		CGContextRelease(context);
	}
	if (NULL != space) {
		CGColorSpaceRelease(space);
	}
	return pixels;
}

/// Turns premultiplied pixels into Android colour ints in place. Returns 1 if every pixel is opaque.
static int unpremultiply(uint32_t *pixels, size_t count)
{
	int opaque = 1;
	size_t i;

	for (i = 0; i < count; i++) {
		uint32_t p = pixels[i];
		uint32_t a = p >> 24;

		if (255 == a) {
			continue;
		}
		opaque = 0;
		if (0 == a) {
			pixels[i] = 0;
		} else {
			uint32_t r = (((p >> 16) & 0xFF) * 255 + a / 2) / a;
			uint32_t g = (((p >> 8) & 0xFF) * 255 + a / 2) / a;
			uint32_t b = ((p & 0xFF) * 255 + a / 2) / a;

			r = (r > 255) ? 255 : r;
			g = (g > 255) ? 255 : g;
			b = (b > 255) ? 255 : b;
			pixels[i] = (a << 24) | (r << 16) | (g << 8) | b;
		}
	}
	return opaque;
}

/// Natives.decodeImage(byte[] data, int offset, int length, int sampleSize, boolean boundsOnly,
/// int[] info) -> int[] pixels, or null if the bytes are not an image (or boundsOnly is set).
static jintArray decodeImage(JNIEnv *env, jclass unused, jbyteArray data, jint offset, jint length,
                             jint sampleSize, jboolean boundsOnly, jintArray infoArray)
{
	jint info[INFO_COUNT] = { 0 };
	jintArray result = NULL;
	CFMutableDataRef bytes = NULL;
	CGImageSourceRef source = NULL;
	CGImageRef image = NULL;
	CFDictionaryRef options = NULL;
	size_t width;
	size_t height;

	(void)unused;
	if ((NULL == data) || (NULL == infoArray) || ((*env)->GetArrayLength(env, infoArray) < INFO_COUNT) ||
	    (offset < 0) || (length < 0) || (offset > (*env)->GetArrayLength(env, data) - length)) {
		jclass failure = (*env)->FindClass(env, "java/lang/IllegalArgumentException");
		if (NULL != failure) {
			(*env)->ThrowNew(env, failure, "bad image data range");
		}
		return NULL;
	}
	(*env)->SetIntArrayRegion(env, infoArray, 0, INFO_COUNT, info);
	if (sampleSize < 1) {
		sampleSize = 1;
	}
	if (0 == length) {
		return NULL;
	}

	bytes = CFDataCreateMutable(kCFAllocatorDefault, length);
	if (NULL == bytes) {
		return NULL;
	}
	CFDataSetLength(bytes, length);
	(*env)->GetByteArrayRegion(env, data, offset, length, (jbyte *)CFDataGetMutableBytePtr(bytes));
	{
		const void *keys[] = { kCGImageSourceShouldCache };
		const void *values[] = { kCFBooleanFalse };
		options = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1,
		                             &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	}
	source = CGImageSourceCreateWithData(bytes, options);
	if ((NULL == source) || (CGImageSourceGetCount(source) < 1)) {
		goto done;
	}
	info[INFO_TYPE] = typeOf(source);

	if (boundsOnly) {
		CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options);
		int w = 0;
		int h = 0;

		if (NULL != properties) {
			CFNumberRef number = CFDictionaryGetValue(properties, kCGImagePropertyPixelWidth);
			if (NULL != number) {
				CFNumberGetValue(number, kCFNumberIntType, &w);
			}
			number = CFDictionaryGetValue(properties, kCGImagePropertyPixelHeight);
			if (NULL != number) {
				CFNumberGetValue(number, kCFNumberIntType, &h);
			}
			{
				CFBooleanRef alpha = CFDictionaryGetValue(properties, kCGImagePropertyHasAlpha);
				info[INFO_HAS_ALPHA] = (NULL != alpha) && CFBooleanGetValue(alpha);
			}
			CFRelease(properties);
		}
		if ((w > 0) && (h > 0)) {
			info[INFO_WIDTH] = (w / sampleSize > 0) ? w / sampleSize : 1;
			info[INFO_HEIGHT] = (h / sampleSize > 0) ? h / sampleSize : 1;
		}
		goto done;
	}

	image = CGImageSourceCreateImageAtIndex(source, 0, options);
	if (NULL == image) {
		goto done;
	}
	width = CGImageGetWidth(image);
	height = CGImageGetHeight(image);
	if ((width == 0) || (height == 0) || (width > INT_MAX) || (height > INT_MAX)) {
		goto done;
	}
	/* Before sampling: ImageIO may unpack the whole image even to draw it smaller. */
	if (width * height > MAX_PIXELS) {
		jclass failure = (*env)->FindClass(env, "java/lang/OutOfMemoryError");
		if (NULL != failure) {
			(*env)->ThrowNew(env, failure, "image too large to decode");
		}
		goto done;
	}
	if (sampleSize > 1) {
		width = (width / (size_t)sampleSize > 0) ? width / (size_t)sampleSize : 1;
		height = (height / (size_t)sampleSize > 0) ? height / (size_t)sampleSize : 1;
	}
	{
		uint32_t *pixels = drawPixels(image, width, height);

		if (NULL == pixels) {
			goto done;
		}
		info[INFO_WIDTH] = (jint)width;
		info[INFO_HEIGHT] = (jint)height;
		info[INFO_HAS_ALPHA] = hasAlphaChannel(image);
		info[INFO_OPAQUE] = unpremultiply(pixels, width * height);
		result = (*env)->NewIntArray(env, (jsize)(width * height));
		if (NULL != result) {
			(*env)->SetIntArrayRegion(env, result, 0, (jsize)(width * height), (const jint *)pixels);
		}
		free(pixels);
	}

done:
	if (!(*env)->ExceptionCheck(env)) {
		(*env)->SetIntArrayRegion(env, infoArray, 0, INFO_COUNT, info);
	}
	if (NULL != image) {
		CGImageRelease(image);
	}
	if (NULL != source) {
		CFRelease(source);
	}
	if (NULL != options) {
		CFRelease(options);
	}
	CFRelease(bytes);
	return result;
}

static void releasePixels(void *info, const void *data, size_t size)
{
	(void)info;
	(void)size;
	free((void *)data);
}

/// Natives.encodeImage(int[] pixels, int width, int height, boolean hasAlpha, int format,
/// int quality) -> byte[] (a JPEG or PNG file), or null on failure.
static jbyteArray encodeImage(JNIEnv *env, jclass unused, jintArray pixelArray, jint width, jint height,
                              jboolean hasAlpha, jint format, jint quality)
{
	size_t count;
	uint32_t *pixels;
	CGBitmapInfo bitmapInfo;
	CGDataProviderRef provider;
	CGColorSpaceRef space;
	CGImageRef image = NULL;
	CFMutableDataRef output = NULL;
	CGImageDestinationRef destination = NULL;
	jbyteArray result = NULL;

	(void)unused;
	if ((NULL == pixelArray) || (width <= 0) || (height <= 0) ||
	    ((size_t)width * (size_t)height > MAX_PIXELS) ||
	    ((*env)->GetArrayLength(env, pixelArray) < width * height)) {
		jclass failure = (*env)->FindClass(env, "java/lang/IllegalArgumentException");
		if (NULL != failure) {
			(*env)->ThrowNew(env, failure, "bad pixel array for encoding");
		}
		return NULL;
	}
	count = (size_t)width * (size_t)height;
	pixels = malloc(count * sizeof(uint32_t));
	if (NULL == pixels) {
		return NULL;
	}
	(*env)->GetIntArrayRegion(env, pixelArray, 0, (jsize)count, (jint *)pixels);

	if (FORMAT_JPEG == format) {
		/* JPEG has no alpha. Android's encoder takes the premultiplied colours, which is the
		 * picture over black; do the same. */
		size_t i;

		for (i = 0; i < count; i++) {
			uint32_t p = pixels[i];
			uint32_t a = p >> 24;

			if (a != 255) {
				uint32_t r = (((p >> 16) & 0xFF) * a + 127) / 255;
				uint32_t g = (((p >> 8) & 0xFF) * a + 127) / 255;
				uint32_t b = ((p & 0xFF) * a + 127) / 255;
				pixels[i] = 0xFF000000u | (r << 16) | (g << 8) | b;
			}
		}
		bitmapInfo = kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little;
	} else {
		bitmapInfo = (hasAlpha ? kCGImageAlphaFirst : kCGImageAlphaNoneSkipFirst) | kCGBitmapByteOrder32Little;
	}

	provider = CGDataProviderCreateWithData(NULL, pixels, count * sizeof(uint32_t), releasePixels);
	if (NULL == provider) {
		free(pixels);
		return NULL;
	}
	space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	image = CGImageCreate((size_t)width, (size_t)height, 8, 32, (size_t)width * 4, space, bitmapInfo,
	                      provider, NULL, false, kCGRenderingIntentDefault);
	CGColorSpaceRelease(space);
	CGDataProviderRelease(provider);
	if (NULL == image) {
		return NULL;
	}

	output = CFDataCreateMutable(kCFAllocatorDefault, 0);
	destination = (NULL == output) ? NULL :
		CGImageDestinationCreateWithData(output, (FORMAT_JPEG == format) ? CFSTR("public.jpeg") : CFSTR("public.png"), 1, NULL);
	if (NULL != destination) {
		CFDictionaryRef properties = NULL;

		if (FORMAT_JPEG == format) {
			double level = (quality < 0) ? 0.0 : (quality > 100) ? 1.0 : quality / 100.0;
			CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberDoubleType, &level);
			const void *keys[] = { kCGImageDestinationLossyCompressionQuality };
			const void *values[] = { number };

			properties = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1,
			                                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
			CFRelease(number);
		}
		CGImageDestinationAddImage(destination, image, properties);
		if (NULL != properties) {
			CFRelease(properties);
		}
		if (CGImageDestinationFinalize(destination)) {
			CFIndex size = CFDataGetLength(output);

			result = (*env)->NewByteArray(env, (jsize)size);
			if (NULL != result) {
				(*env)->SetByteArrayRegion(env, result, 0, (jsize)size, (const jbyte *)CFDataGetBytePtr(output));
			}
		}
		CFRelease(destination);
	}
	if (NULL != output) {
		CFRelease(output);
	}
	CGImageRelease(image);
	return result;
}

int shukan_images_register(JNIEnv *env, jclass natives)
{
	static const JNINativeMethod methods[] = {
		{ "decodeImage", "([BIIIZ[I)[I", (void *)decodeImage },
		{ "encodeImage", "([IIIZII)[B", (void *)encodeImage },
	};

	return (0 == (*env)->RegisterNatives(env, natives, methods, sizeof(methods) / sizeof(methods[0]))) ? 0 : -1;
}
