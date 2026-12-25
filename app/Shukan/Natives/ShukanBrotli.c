//
//  ShukanBrotli.c
//  Shukan
//
//  Decompresses Brotli answers with the Compression framework (part of iOS and macOS), for the host's
//  okhttp3.brotli.Brotli. One handle is one stream; the Java side calls it from one thread at a time
//  and closes it exactly once.
//

#include "ShukanNatives.h"

#include <compression.h>
#include <stdint.h>
#include <stdlib.h>

/* The values of Natives.brotliDecode besides a byte count. */
#define BROTLI_END -1
#define BROTLI_FAILED -2

typedef struct {
	compression_stream stream;
	compression_status status; /* of the last call; nothing is asked of a stream that ended or failed */
} Decoder;

static jlong brotliOpen(JNIEnv *env, jclass type)
{
	Decoder *decoder = calloc(1, sizeof(*decoder));

	(void)env;
	(void)type;
	if ((NULL != decoder) && (COMPRESSION_STATUS_OK !=
	    compression_stream_init(&decoder->stream, COMPRESSION_STREAM_DECODE, COMPRESSION_BROTLI))) {
		free(decoder);
		decoder = NULL;
	}
	return (jlong)(intptr_t)decoder;
}

/* Decompresses from in[inOffset, +inLength) into out[0, outLength); used[0] is how much of the input it
 * took. `last`: no input follows. Returns the bytes written, BROTLI_END once the stream is complete and
 * everything was written, or BROTLI_FAILED. */
static jint brotliDecode(JNIEnv *env, jclass type, jlong handle, jbyteArray in, jint inOffset, jint inLength,
	jboolean last, jbyteArray out, jint outLength, jintArray used)
{
	Decoder *decoder = (Decoder *)(intptr_t)handle;
	compression_stream *stream = &decoder->stream;
	jint taken = 0;
	jint written = 0;
	uint8_t *source;
	uint8_t *target;

	(void)type;
	if ((inOffset < 0) || (inLength < 0) || (outLength < 0) ||
	    (inLength > (*env)->GetArrayLength(env, in) - inOffset) || (outLength > (*env)->GetArrayLength(env, out))) {
		return BROTLI_FAILED;
	}
	if (COMPRESSION_STATUS_OK != decoder->status) {
		return (COMPRESSION_STATUS_END == decoder->status) ? BROTLI_END : BROTLI_FAILED;
	}
	source = (*env)->GetPrimitiveArrayCritical(env, in, NULL);
	target = (NULL != source) ? (*env)->GetPrimitiveArrayCritical(env, out, NULL) : NULL;
	if (NULL != target) {
		stream->src_ptr = source + inOffset;
		stream->src_size = (size_t)inLength;
		stream->dst_ptr = target;
		stream->dst_size = (size_t)outLength;
		decoder->status = compression_stream_process(stream, last ? COMPRESSION_STREAM_FINALIZE : 0);
		taken = inLength - (jint)stream->src_size;
		written = outLength - (jint)stream->dst_size;
		(*env)->ReleasePrimitiveArrayCritical(env, out, target, 0);
	}
	if (NULL != source) {
		(*env)->ReleasePrimitiveArrayCritical(env, in, source, JNI_ABORT);
	}
	if (NULL == target) {
		return BROTLI_FAILED;
	}
	(*env)->SetIntArrayRegion(env, used, 0, 1, &taken);
	if (written > 0) {
		return written; /* the end or an error is reported by the next call */
	}
	switch (decoder->status) {
	case COMPRESSION_STATUS_OK:
		return 0;
	case COMPRESSION_STATUS_END:
		return BROTLI_END;
	default:
		return BROTLI_FAILED;
	}
}

static void brotliClose(JNIEnv *env, jclass type, jlong handle)
{
	Decoder *decoder = (Decoder *)(intptr_t)handle;

	(void)env;
	(void)type;
	compression_stream_destroy(&decoder->stream);
	free(decoder);
}

int shukan_brotli_register(JNIEnv *env, jclass natives)
{
	static JNINativeMethod methods[] = {
		{ "brotliOpen", "()J", (void *)brotliOpen },
		{ "brotliDecode", "(J[BIIZ[BI[I)I", (void *)brotliDecode },
		{ "brotliClose", "(J)V", (void *)brotliClose },
	};

	return (JNI_OK == (*env)->RegisterNatives(env, natives, methods, sizeof(methods) / sizeof(methods[0]))) ? 0 : -1;
}
