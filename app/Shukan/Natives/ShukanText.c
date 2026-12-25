//
//  ShukanText.c
//  Shukan
//
//  Text for the android.graphics and android.text stand-ins, on CoreText: measuring a line, finding
//  line breaks, and drawing a line into a bitmap's pixels (Android colour ints). Fonts are a family
//  name ("sans-serif" is the system font, "serif" Times New Roman, "monospace" Courier, anything else
//  a font name) or a font file, plus bold and italic bits. CoreText falls back to other fonts for
//  characters the font lacks.
//

#include "ShukanNatives.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define STYLE_BOLD 1
#define STYLE_ITALIC 2

/// Paint's textScaleX, textSkewX and letterSpacing (in ems), applied to measuring, breaking and drawing.
typedef struct {
	CGFloat scaleX;
	CGFloat skewX;
	CGFloat letterSpacing;
} TextShape;

static CTFontRef createPlainFont(JNIEnv *env, jstring family, jobject file, jint style, CGFloat size);

/// The font with the paint's horizontal scale and skew in its matrix (Android's skew is x += skewX * y
/// with y down; a font matrix works with y up, hence the sign).
static CTFontRef createFont(JNIEnv *env, jstring family, jobject file, jint style, CGFloat size, TextShape shape)
{
	CTFontRef font = createPlainFont(env, family, file, style, size);

	if ((NULL != font) && ((1 != shape.scaleX) || (0 != shape.skewX))) {
		CGAffineTransform matrix = CGAffineTransformMake(shape.scaleX, 0, -shape.skewX, 1, 0, 0);
		CTFontRef shaped = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font), &matrix, NULL);

		if (NULL != shaped) {
			CFRelease(font);
			font = shaped;
		}
	}
	return font;
}

static CTFontRef createPlainFont(JNIEnv *env, jstring family, jobject file, jint style, CGFloat size)
{
	CTFontRef font = NULL;
	CTFontSymbolicTraits traits = 0;

	if (size <= 0) {
		size = 12;
	}
	if (NULL != file) {
		jfieldID field = (*env)->GetFieldID(env, (*env)->GetObjectClass(env, file), "font", "J");
		CGFontRef graphicsFont = (NULL != field) ? (CGFontRef)(intptr_t)(*env)->GetLongField(env, file, field) : NULL;

		if (NULL != graphicsFont) {
			font = CTFontCreateWithGraphicsFont(graphicsFont, size, NULL, NULL);
		}
	}
	if ((NULL == font) && (NULL != family)) {
		const char *name = (*env)->GetStringUTFChars(env, family, NULL);
		if (NULL != name) {
			const char *postScript = NULL;

			if (0 == strcmp(name, "serif")) {
				postScript = "TimesNewRomanPSMT";
			} else if (0 == strcmp(name, "monospace")) {
				postScript = "Courier";
			} else if ((0 != strcmp(name, "sans-serif")) && ('\0' != name[0])) {
				postScript = name;
			}
			if (NULL != postScript) {
				CFStringRef fontName = CFStringCreateWithCString(kCFAllocatorDefault, postScript, kCFStringEncodingUTF8);
				if (NULL != fontName) {
					font = CTFontCreateWithName(fontName, size, NULL);
					CFRelease(fontName);
				}
			}
			(*env)->ReleaseStringUTFChars(env, family, name);
		}
	}
	if (NULL == font) {
		font = CTFontCreateUIFontForLanguage((style & STYLE_BOLD) ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem,
		                                     size, NULL);
	}
	if (style & STYLE_BOLD) {
		traits |= kCTFontBoldTrait;
	}
	if (style & STYLE_ITALIC) {
		traits |= kCTFontItalicTrait;
	}
	if ((NULL != font) && (0 != traits) && ((CTFontGetSymbolicTraits(font) & traits) != traits)) {
		CTFontRef styled = CTFontCreateCopyWithSymbolicTraits(font, size, NULL, traits, traits);
		if (NULL != styled) {
			CFRelease(font);
			font = styled;
		}
	}
	return font;
}

static CFAttributedStringRef createText(JNIEnv *env, jstring text, CTFontRef font, TextShape shape)
{
	const jchar *chars = (*env)->GetStringChars(env, text, NULL);
	CFStringRef string;
	CFAttributedStringRef result;
	CGFloat kern = shape.letterSpacing * CTFontGetSize(font);
	CFNumberRef kernNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberCGFloatType, &kern);
	const void *keys[] = { kCTFontAttributeName, kCTForegroundColorFromContextAttributeName, kCTKernAttributeName };
	const void *values[] = { font, kCFBooleanTrue, kernNumber };
	CFDictionaryRef attributes;

	if ((NULL == chars) || (NULL == kernNumber)) {
		if (NULL != chars) {
			(*env)->ReleaseStringChars(env, text, chars);
		}
		if (NULL != kernNumber) {
			CFRelease(kernNumber);
		}
		return NULL;
	}
	string = CFStringCreateWithCharacters(kCFAllocatorDefault, (const UniChar *)chars, (*env)->GetStringLength(env, text));
	(*env)->ReleaseStringChars(env, text, chars);
	if (NULL == string) {
		CFRelease(kernNumber);
		return NULL;
	}
	attributes = CFDictionaryCreate(kCFAllocatorDefault, keys, values, (0 != kern) ? 3 : 2,
	                                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	result = CFAttributedStringCreate(kCFAllocatorDefault, string, attributes);
	CFRelease(attributes);
	CFRelease(string);
	CFRelease(kernNumber);
	return result;
}

static void throwJava(JNIEnv *env, const char *className, const char *message)
{
	jclass failure = (*env)->FindClass(env, className);

	if (NULL != failure) {
		(*env)->ThrowNew(env, failure, message);
	}
}

/// Natives.fontOpen(String path) -> CGFontRef
static jlong fontOpen(JNIEnv *env, jclass unused, jstring path)
{
	const char *file = (NULL != path) ? (*env)->GetStringUTFChars(env, path, NULL) : NULL;
	CGDataProviderRef provider;
	CGFontRef font = NULL;

	(void)unused;
	if (NULL == file) {
		return 0;
	}
	provider = CGDataProviderCreateWithFilename(file);
	(*env)->ReleaseStringUTFChars(env, path, file);
	if (NULL != provider) {
		font = CGFontCreateWithDataProvider(provider);
		CGDataProviderRelease(provider);
	}
	return (jlong)(intptr_t)font;
}

/// Natives.fontClose(long font)
static void fontClose(JNIEnv *env, jclass unused, jlong font)
{
	(void)env;
	(void)unused;
	CGFontRelease((CGFontRef)(intptr_t)font);
}

/// Natives.textMeasure(String text, String family, FontFile file, int style, float size, ..., float[] out)
static void textMeasure(JNIEnv *env, jclass unused, jstring text, jstring family, jobject file, jint style,
                        jfloat size, jfloat scaleX, jfloat skewX, jfloat letterSpacing, jfloatArray outArray)
{
	jfloat out[10] = { 0 };
	TextShape shape = { scaleX, skewX, letterSpacing };
	CTFontRef font;

	(void)unused;
	if ((NULL == text) || (NULL == outArray) || ((*env)->GetArrayLength(env, outArray) < 10)) {
		throwJava(env, "java/lang/IllegalArgumentException", "textMeasure");
		return;
	}
	font = createFont(env, family, file, style, size, shape);
	if (NULL == font) {
		throwJava(env, "java/lang/RuntimeException", "no font");
		return;
	}
	{
		CGRect box = CTFontGetBoundingBox(font);

		out[1] = (jfloat)-CTFontGetAscent(font);
		out[2] = (jfloat)CTFontGetDescent(font);
		out[3] = (jfloat)CTFontGetLeading(font);
		out[4] = (jfloat)-(box.origin.y + box.size.height);
		out[5] = (jfloat)-box.origin.y;
		/* As on Android, top is never below ascent nor bottom above descent. */
		out[4] = (out[4] < out[1]) ? out[4] : out[1];
		out[5] = (out[5] > out[2]) ? out[5] : out[2];
	}
	if ((*env)->GetStringLength(env, text) > 0) {
		CFAttributedStringRef string = createText(env, text, font, shape);
		if (NULL != string) {
			CTLineRef line = CTLineCreateWithAttributedString(string);
			if (NULL != line) {
				CGRect ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);

				out[0] = (jfloat)CTLineGetTypographicBounds(line, NULL, NULL, NULL);
				if (!CGRectIsEmpty(ink) && !CGRectIsInfinite(ink)) {
					/* Left, top, right, bottom, with y down. */
					out[6] = (jfloat)CGRectGetMinX(ink);
					out[7] = (jfloat)-CGRectGetMaxY(ink);
					out[8] = (jfloat)CGRectGetMaxX(ink);
					out[9] = (jfloat)-CGRectGetMinY(ink);
				}
				CFRelease(line);
			}
			CFRelease(string);
		}
	}
	CFRelease(font);
	(*env)->SetFloatArrayRegion(env, outArray, 0, 10, out);
}

/// Natives.textBreak(String text, String family, FontFile file, int style, float size, float width) -> int[]
static jintArray textBreak(JNIEnv *env, jclass unused, jstring text, jstring family, jobject file, jint style,
                           jfloat size, jfloat scaleX, jfloat skewX, jfloat letterSpacing, jfloat width)
{
	TextShape shape = { scaleX, skewX, letterSpacing };
	CTFontRef font;
	CFAttributedStringRef string;
	CTTypesetterRef typesetter = NULL;
	jint *ends = NULL;
	jsize count = 0;
	jintArray result = NULL;
	CFIndex length;
	CFIndex start = 0;

	(void)unused;
	if (NULL == text) {
		throwJava(env, "java/lang/NullPointerException", "text");
		return NULL;
	}
	length = (*env)->GetStringLength(env, text);
	if (0 == length) {
		return (*env)->NewIntArray(env, 0);
	}
	font = createFont(env, family, file, style, size, shape);
	if (NULL == font) {
		throwJava(env, "java/lang/RuntimeException", "no font");
		return NULL;
	}
	string = createText(env, text, font, shape);
	if (NULL != string) {
		typesetter = CTTypesetterCreateWithAttributedString(string);
	}
	ends = malloc(sizeof(jint) * (size_t)length);
	if ((NULL != typesetter) && (NULL != ends)) {
		while (start < length) {
			CFIndex taken = CTTypesetterSuggestLineBreak(typesetter, start, (width > 0) ? width : 0);
			if (taken <= 0) {
				/* Nothing fits: one character (a whole surrogate pair or combining sequence) per line. */
				taken = CFStringGetRangeOfComposedCharactersAtIndex(CFAttributedStringGetString(string), start).length;
				if (taken <= 0) {
					taken = 1;
				}
			}
			start += taken;
			ends[count++] = (jint)((start < length) ? start : length);
		}
		result = (*env)->NewIntArray(env, count);
		if (NULL != result) {
			(*env)->SetIntArrayRegion(env, result, 0, count, ends);
		}
	}
	free(ends);
	if (NULL != typesetter) {
		CFRelease(typesetter);
	}
	if (NULL != string) {
		CFRelease(string);
	}
	CFRelease(font);
	return result;
}

/// Natives.textHasGlyph(String text, String family, FontFile file, int style) -> boolean
static jboolean textHasGlyph(JNIEnv *env, jclass unused, jstring text, jstring family, jobject file, jint style)
{
	CTFontRef font;
	CTFontRef used = NULL;
	CFStringRef string = NULL;
	const jchar *chars;
	CGGlyph *glyphs;
	CFIndex length;
	jboolean result = JNI_FALSE;

	(void)unused;
	if (NULL == text) {
		throwJava(env, "java/lang/NullPointerException", "text");
		return JNI_FALSE;
	}
	length = (*env)->GetStringLength(env, text);
	if (0 == length) {
		return JNI_FALSE;
	}
	font = createPlainFont(env, family, file, style, 12);
	if (NULL == font) {
		throwJava(env, "java/lang/RuntimeException", "no font");
		return JNI_FALSE;
	}
	chars = (*env)->GetStringChars(env, text, NULL);
	if (NULL == chars) {
		CFRelease(font);
		return JNI_FALSE;
	}
	string = CFStringCreateWithCharacters(kCFAllocatorDefault, (const UniChar *)chars, length);
	/* The font CoreText would draw the text's first characters with: this one, or a fallback. */
	used = (NULL != string) ? CTFontCreateForString(font, string, CFRangeMake(0, length)) : NULL;
	glyphs = malloc(sizeof(CGGlyph) * (size_t)length);
	if ((NULL != used) && (NULL != glyphs)) {
		/* LastResort maps every code point to a placeholder box: that is no glyph, as on Android. */
		CFStringRef name = CTFontCopyPostScriptName(used);
		int placeholder = (NULL != name) && (kCFCompareEqualTo == CFStringCompare(name, CFSTR("LastResort"), 0));

		if (NULL != name) {
			CFRelease(name);
		}
		if (!placeholder) {
			result = CTFontGetGlyphsForCharacters(used, (const UniChar *)chars, glyphs, length) ? JNI_TRUE : JNI_FALSE;
		}
	}
	free(glyphs);
	(*env)->ReleaseStringChars(env, text, chars);
	if (NULL != used) {
		CFRelease(used);
	}
	if (NULL != string) {
		CFRelease(string);
	}
	CFRelease(font);
	return result;
}

/// Natives.textDraw(...): see shukan.host.natives.Natives.
static void textDraw(JNIEnv *env, jclass unused, jintArray pixelArray, jint bitmapWidth, jint left, jint top,
                     jint right, jint bottom, jstring text, jstring family, jobject file, jint style, jfloat size,
                     jfloat scaleX, jfloat skewX, jfloat letterSpacing, jint color, jint paintStyle,
                     jfloat strokeWidth, jint join, jboolean antiAlias,
                     jfloat x, jfloat y, jfloatArray matrixArray)
{
	TextShape shape = { scaleX, skewX, letterSpacing };
	size_t width;
	size_t height;
	uint32_t *pixels;
	jfloat m[6];
	CTFontRef font = NULL;
	CFAttributedStringRef string = NULL;
	CTLineRef line = NULL;
	CGColorSpaceRef space = NULL;
	CGContextRef context = NULL;
	size_t row;
	size_t i;

	(void)unused;
	if ((NULL == pixelArray) || (NULL == text) || (NULL == matrixArray) || (bitmapWidth <= 0) ||
	    (left < 0) || (top < 0) || (right > bitmapWidth) || (left >= right) || (top >= bottom) ||
	    ((jlong)bottom * bitmapWidth > (*env)->GetArrayLength(env, pixelArray)) ||
	    ((*env)->GetArrayLength(env, matrixArray) < 6)) {
		throwJava(env, "java/lang/IllegalArgumentException", "textDraw");
		return;
	}
	width = (size_t)(right - left);
	height = (size_t)(bottom - top);
	(*env)->GetFloatArrayRegion(env, matrixArray, 0, 6, m);
	pixels = malloc(width * height * sizeof(uint32_t));
	if (NULL == pixels) {
		throwJava(env, "java/lang/OutOfMemoryError", "textDraw");
		return;
	}
	for (row = 0; row < height; row++) {
		(*env)->GetIntArrayRegion(env, pixelArray, (jsize)((top + (jint)row) * bitmapWidth + left), (jsize)width,
		                          (jint *)(pixels + row * width));
	}
	/* To premultiplied, for CoreGraphics. */
	for (i = 0; i < width * height; i++) {
		uint32_t p = pixels[i];
		uint32_t a = p >> 24;

		if (a != 255) {
			uint32_t r = (((p >> 16) & 0xFF) * a + 127) / 255;
			uint32_t g = (((p >> 8) & 0xFF) * a + 127) / 255;
			uint32_t b = ((p & 0xFF) * a + 127) / 255;
			pixels[i] = (a << 24) | (r << 16) | (g << 8) | b;
		}
	}

	/* The skew goes in the text matrix below rather than the font, where it would act after the flip. */
	font = createFont(env, family, file, style, size, (TextShape){ scaleX, 0, letterSpacing });
	string = (NULL != font) ? createText(env, text, font, shape) : NULL;
	line = (NULL != string) ? CTLineCreateWithAttributedString(string) : NULL;
	space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	if ((NULL != line) && (NULL != space)) {
		context = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space,
		                                kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
	}
	if (NULL != context) {
		CGFloat alpha = ((uint32_t)color >> 24) / 255.0;
		CGFloat red = (((uint32_t)color >> 16) & 0xFF) / 255.0;
		CGFloat green = (((uint32_t)color >> 8) & 0xFF) / 255.0;
		CGFloat blue = ((uint32_t)color & 0xFF) / 255.0;

		/* Android's coordinates: y down, origin at the bitmap's top left, then the canvas transform. */
		CGContextTranslateCTM(context, 0, (CGFloat)height);
		CGContextScaleCTM(context, 1, -1);
		CGContextTranslateCTM(context, -(CGFloat)left, -(CGFloat)top);
		CGContextConcatCTM(context, CGAffineTransformMake(m[0], m[3], m[1], m[4], m[2], m[5]));
		/* Glyph space is y up: flip it, and Android's x += skewX * y (y down) is x -= skewX * y there. */
		CGContextSetTextMatrix(context, CGAffineTransformMake(1, 0, -skewX, -1, 0, 0));
		CGContextSetShouldAntialias(context, antiAlias ? true : false);
		CGContextSetRGBFillColor(context, red, green, blue, alpha);
		CGContextSetRGBStrokeColor(context, red, green, blue, alpha);
		CGContextSetLineWidth(context, (strokeWidth > 0) ? strokeWidth : 1);
		CGContextSetLineJoin(context, (1 == join) ? kCGLineJoinRound : (2 == join) ? kCGLineJoinBevel : kCGLineJoinMiter);
		CGContextSetTextDrawingMode(context, (1 == paintStyle) ? kCGTextStroke : (2 == paintStyle) ? kCGTextFillStroke : kCGTextFill);
		CGContextSetTextPosition(context, x, y);
		CTLineDraw(line, context);
		CGContextRelease(context);

		/* Back to Android colour ints. */
		for (i = 0; i < width * height; i++) {
			uint32_t p = pixels[i];
			uint32_t a = p >> 24;

			if (0 == a) {
				pixels[i] = 0;
			} else if (a != 255) {
				uint32_t r = (((p >> 16) & 0xFF) * 255 + a / 2) / a;
				uint32_t g = (((p >> 8) & 0xFF) * 255 + a / 2) / a;
				uint32_t b = ((p & 0xFF) * 255 + a / 2) / a;
				pixels[i] = (a << 24) | ((r > 255 ? 255 : r) << 16) | ((g > 255 ? 255 : g) << 8) | (b > 255 ? 255 : b);
			}
		}
		for (row = 0; row < height; row++) {
			(*env)->SetIntArrayRegion(env, pixelArray, (jsize)((top + (jint)row) * bitmapWidth + left), (jsize)width,
			                          (const jint *)(pixels + row * width));
		}
	}
	if (NULL != space) {
		CGColorSpaceRelease(space);
	}
	if (NULL != line) {
		CFRelease(line);
	}
	if (NULL != string) {
		CFRelease(string);
	}
	if (NULL != font) {
		CFRelease(font);
	}
	free(pixels);
}

int shukan_text_register(JNIEnv *env, jclass natives)
{
	static const JNINativeMethod methods[] = {
		{ "fontOpen", "(Ljava/lang/String;)J", (void *)fontOpen },
		{ "fontClose", "(J)V", (void *)fontClose },
		{ "textMeasure", "(Ljava/lang/String;Ljava/lang/String;Lshukan/host/natives/FontFile;IFFFF[F)V", (void *)textMeasure },
		{ "textBreak", "(Ljava/lang/String;Ljava/lang/String;Lshukan/host/natives/FontFile;IFFFFF)[I", (void *)textBreak },
		{ "textHasGlyph", "(Ljava/lang/String;Ljava/lang/String;Lshukan/host/natives/FontFile;I)Z", (void *)textHasGlyph },
		{ "textDraw", "([IIIIIILjava/lang/String;Ljava/lang/String;Lshukan/host/natives/FontFile;IFFFFIIFIZFF[F)V", (void *)textDraw },
	};

	return (0 == (*env)->RegisterNatives(env, natives, methods, sizeof(methods) / sizeof(methods[0]))) ? 0 : -1;
}
