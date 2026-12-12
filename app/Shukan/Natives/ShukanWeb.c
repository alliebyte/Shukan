//
//  ShukanWeb.c
//  Shukan
//
//  The channel between the host (Java) and the app's web views (WebKit, in Swift): Cloudflare
//  solving and the android.webkit.WebView stand-in (shukan.host.web in ../host).
//
//  Both directions carry one UTF-8 JSON object per message. Java sends with Natives.webSend, which
//  hands the bytes to the handler the app installed (shukan_web_install); the handler must return at
//  once (it copies the bytes and moves to the main thread). The app answers with shukan_web_post,
//  which queues the bytes here; a Java thread takes them with Natives.webNextEvent, waiting up to a
//  given time. Nothing calls into Java from a native thread, so no thread has to be attached to the
//  VM. Without an installed handler (the Mac dylib, or the app before it starts its web bridge),
//  webAvailable is false and webSend refuses.
//

#include "ShukanNatives.h"

#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

typedef struct ShukanWebEvent {
	struct ShukanWebEvent *next;
	size_t length;
	char bytes[];
} ShukanWebEvent;

/* Events not taken within this many are dropped, oldest first: a host that stopped listening must
 * not make the app grow without bound. */
#define SHUKAN_WEB_MAX_QUEUED 4096

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t arrived = PTHREAD_COND_INITIALIZER;
static ShukanWebEvent *head = NULL;
static ShukanWebEvent *tail = NULL;
static size_t queued = 0;
static shukan_web_handler installed = NULL;

void shukan_web_install(shukan_web_handler handler)
{
	pthread_mutex_lock(&lock);
	installed = handler;
	pthread_mutex_unlock(&lock);
}

void shukan_web_post(const char *json, size_t length)
{
	ShukanWebEvent *event;

	if ((NULL == json) || (0 == length)) {
		return;
	}
	event = malloc(sizeof(ShukanWebEvent) + length);
	if (NULL == event) {
		return;
	}
	event->next = NULL;
	event->length = length;
	memcpy(event->bytes, json, length);

	pthread_mutex_lock(&lock);
	if (queued >= SHUKAN_WEB_MAX_QUEUED) {
		ShukanWebEvent *oldest = head;
		head = oldest->next;
		if (NULL == head) {
			tail = NULL;
		}
		queued -= 1;
		free(oldest);
	}
	if (NULL == tail) {
		head = event;
	} else {
		tail->next = event;
	}
	tail = event;
	queued += 1;
	pthread_cond_signal(&arrived);
	pthread_mutex_unlock(&lock);
}

static jboolean JNICALL webAvailable(JNIEnv *env, jclass cls)
{
	jboolean available;

	(void)env;
	(void)cls;
	pthread_mutex_lock(&lock);
	available = (NULL != installed) ? JNI_TRUE : JNI_FALSE;
	pthread_mutex_unlock(&lock);
	return available;
}

static jboolean JNICALL webSend(JNIEnv *env, jclass cls, jbyteArray message)
{
	shukan_web_handler handler;
	jsize length;
	jbyte *bytes;

	(void)cls;
	if (NULL == message) {
		return JNI_FALSE;
	}
	pthread_mutex_lock(&lock);
	handler = installed;
	pthread_mutex_unlock(&lock);
	if (NULL == handler) {
		return JNI_FALSE;
	}
	length = (*env)->GetArrayLength(env, message);
	bytes = (*env)->GetByteArrayElements(env, message, NULL);
	if (NULL == bytes) {
		return JNI_FALSE; /* OutOfMemoryError pending */
	}
	handler((const char *)bytes, (size_t)length);
	(*env)->ReleaseByteArrayElements(env, message, bytes, JNI_ABORT);
	return JNI_TRUE;
}

/* The next event, waiting at most timeoutMs (0: do not wait); null if none arrived. */
static jbyteArray JNICALL webNextEvent(JNIEnv *env, jclass cls, jlong timeoutMs)
{
	ShukanWebEvent *event = NULL;
	jbyteArray result = NULL;

	(void)cls;
	pthread_mutex_lock(&lock);
	if ((NULL == head) && (timeoutMs > 0)) {
		struct timeval now;
		struct timespec until;
		long long nanos;

		gettimeofday(&now, NULL);
		nanos = (long long)now.tv_usec * 1000LL + (long long)(timeoutMs % 1000) * 1000000LL;
		until.tv_sec = now.tv_sec + (time_t)(timeoutMs / 1000) + (time_t)(nanos / 1000000000LL);
		until.tv_nsec = (long)(nanos % 1000000000LL);
		while (NULL == head) {
			if (ETIMEDOUT == pthread_cond_timedwait(&arrived, &lock, &until)) {
				break;
			}
		}
	}
	if (NULL != head) {
		event = head;
		head = event->next;
		if (NULL == head) {
			tail = NULL;
		}
		queued -= 1;
	}
	pthread_mutex_unlock(&lock);

	if (NULL == event) {
		return NULL;
	}
	result = (*env)->NewByteArray(env, (jsize)event->length);
	if (NULL != result) {
		(*env)->SetByteArrayRegion(env, result, 0, (jsize)event->length, (const jbyte *)event->bytes);
	}
	free(event);
	return result;
}

int shukan_web_register(JNIEnv *env, jclass natives)
{
	static JNINativeMethod methods[] = {
		{ "webAvailable", "()Z", (void *)webAvailable },
		{ "webSend", "([B)Z", (void *)webSend },
		{ "webNextEvent", "(J)[B", (void *)webNextEvent },
	};

	return (JNI_OK == (*env)->RegisterNatives(env, natives, methods, sizeof(methods) / sizeof(methods[0]))) ? 0 : -1;
}
