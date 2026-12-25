//
//  ShukanHTTP.m
//  Shukan
//
//  The native half of the host's URLSession transport (shukan.host.network in ../host): one HTTP
//  exchange (one request, one response, no redirects followed) on URLSession, driven from Java
//  through a handle. OkHttp stays in charge of everything above the exchange: interceptors,
//  redirects, cookies, retries and header rules. So this session:
//
//  - never follows a redirect (the 3xx response is handed back as it is),
//  - keeps no cookies, no cache and no credentials (OkHttp's cookie jar is the only one),
//  - evaluates server certificates with the system's default trust (no delegate override).
//
//  Body deliveries never wait for Java on the shared delegate queue. Up to MEMORY_LIMIT bytes
//  are held in memory per exchange, with excess deliveries appended to an unlinked temporary file.
//  The memory prefix is read first, then the file. Its reserved size is released when the file is
//  drained or the exchange is closed. The disk limits count the entire file, including read bytes.
//  Local file I/O can delay a callback, but its progress does not depend on any consumer.
//  Nothing here logs: URLs, headers and bodies may carry tokens or cookies.
//
//  Handles: shukan_http_start returns a retained state object as a jlong. Java calls every other
//  function on that handle from one thread at a time and calls close exactly once, after which the
//  handle is never used again (shukan.host.network.NativeHttpExchange).
//

#include "ShukanNatives.h"

#import <CFNetwork/CFProxySupport.h>
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/time.h>
#include <unistd.h>

#if !__has_feature(objc_arc)
#error "ShukanHTTP.m needs ARC"
#endif

#define MEMORY_LIMIT (1024 * 1024)
#define EXCHANGE_DISK_LIMIT (128L * 1024 * 1024)
#define TOTAL_DISK_LIMIT (256L * 1024 * 1024)

/* Values returned by httpAwait (Natives.HTTP_*). */
#define AWAIT_PENDING 0
#define AWAIT_RESPONSE 1
#define AWAIT_FAILED 2

/* Values returned by httpRead besides a byte count. */
#define READ_NOTHING_YET 0
#define READ_END (-1)
#define READ_FAILED (-2)

/* Error domains reported by httpFailure. */
#define DOMAIN_NONE 0
#define DOMAIN_URL 1
#define DOMAIN_POSIX 2
#define DOMAIN_OTHER 3
#define DOMAIN_SHUKAN 4

/* Codes in DOMAIN_SHUKAN. */
#define ERROR_SPOOL_LIMIT 1
#define ERROR_SPOOL_IO 2

static atomic_long liveExchanges;
static atomic_long mostBuffered;
static atomic_long largestDelivery;
static atomic_long rejectedSpools;
static atomic_long diskBytes;
static atomic_long peakDiskBytes;

static void raiseTo(atomic_long *most, long value)
{
	long previous = atomic_load(most);

	while ((value > previous) && !atomic_compare_exchange_weak(most, &previous, value)) {
	}
}

@interface SKHTTPExchange : NSObject
@property (nonatomic, strong) NSURLSessionDataTask *task;
@end

@implementation SKHTTPExchange {
@public
	pthread_mutex_t lock;
	pthread_cond_t changed;
	int phase;              /* AWAIT_* */
	BOOL complete;          /* didCompleteWithError has run */
	BOOL closed;            /* Java closed the handle */
	BOOL spoolFailed;       /* terminal local storage error, even before didComplete */
	long errorCode;
	int errorDomain;
	long long bytesSent;
	BOOL hadResponse;
	NSInteger status;
	NSArray<NSString *> *headers; /* name, value, name, value ... */
	NSMutableArray<NSData *> *chunks;
	size_t chunkOffset;     /* bytes of chunks[0] already read */
	size_t buffered;        /* bytes waiting in chunks */
	int spool;              /* unlinked file descriptor or -1 */
	long spoolSize;         /* bytes reserved for the entire file */
	long spoolOffset;       /* bytes of the file already read */
}

- (instancetype)init
{
	if ((self = [super init])) {
		pthread_mutex_init(&lock, NULL);
		pthread_cond_init(&changed, NULL);
		chunks = [NSMutableArray array];
		spool = -1;
		phase = AWAIT_PENDING;
		atomic_fetch_add(&liveExchanges, 1);
	}
	return self;
}

- (void)dealloc
{
	if (spool >= 0) {
		close(spool);
		atomic_fetch_sub(&diskBytes, spoolSize);
	}
	pthread_cond_destroy(&changed);
	pthread_mutex_destroy(&lock);
	atomic_fetch_sub(&liveExchanges, 1);
}

@end

/// The session's delegate. Tasks are matched to their exchange through a map, because per-task
/// delegates are not needed and the session-level delegate methods are documented for all OS versions
/// the app supports.
@interface SKHTTPDelegate : NSObject <NSURLSessionDataDelegate>
@end

static NSMutableDictionary<NSNumber *, SKHTTPExchange *> *exchangesByTask;
static pthread_mutex_t exchangesLock = PTHREAD_MUTEX_INITIALIZER;

static SKHTTPExchange *exchangeForTask(NSURLSessionTask *task)
{
	SKHTTPExchange *exchange;

	pthread_mutex_lock(&exchangesLock);
	exchange = exchangesByTask[@(task.taskIdentifier)];
	pthread_mutex_unlock(&exchangesLock);
	return exchange;
}

static void forgetTask(NSURLSessionTask *task)
{
	pthread_mutex_lock(&exchangesLock);
	[exchangesByTask removeObjectForKey:@(task.taskIdentifier)];
	pthread_mutex_unlock(&exchangesLock);
}

static int domainKind(NSString *domain)
{
	if ([domain isEqualToString:NSURLErrorDomain]) {
		return DOMAIN_URL;
	}
	if ([domain isEqualToString:NSPOSIXErrorDomain]) {
		return DOMAIN_POSIX;
	}
	return DOMAIN_OTHER;
}

static void deadline(struct timespec *when, int waitMillis)
{
	struct timeval now;
	long long nanos;

	gettimeofday(&now, NULL);
	nanos = (long long)now.tv_usec * 1000LL + (long long)(waitMillis > 0 ? waitMillis : 0) * 1000000LL;
	when->tv_sec = now.tv_sec + (time_t)(nanos / 1000000000LL);
	when->tv_nsec = (long)(nanos % 1000000000LL);
}

static int openSpool(void)
{
	char path[PATH_MAX];
	NSString *template = [NSTemporaryDirectory() stringByAppendingPathComponent:@"shukan-http.XXXXXX"];
	if (![template getFileSystemRepresentation:path maxLength:sizeof(path)]) {
		return -1;
	}
	int fd = mkostemp(path, O_CLOEXEC);
	if (fd >= 0 && unlink(path) != 0) {
		close(fd);
		return -1;
	}
	return fd;
}

/// All spool operations run with the exchange locked.
static void discardSpool(SKHTTPExchange *exchange)
{
	if (exchange->spool >= 0) {
		close(exchange->spool);
		exchange->spool = -1;
		atomic_fetch_sub(&diskBytes, exchange->spoolSize);
		exchange->spoolSize = 0;
		exchange->spoolOffset = 0;
	}
}

static int appendToSpool(SKHTTPExchange *exchange, NSData *data)
{
	if (data.length > (NSUInteger)(EXCHANGE_DISK_LIMIT - exchange->spoolSize)) {
		return ERROR_SPOOL_LIMIT;
	}
	if (exchange->spool < 0) {
		exchange->spool = openSpool();
		if (exchange->spool < 0) {
			return ERROR_SPOOL_IO;
		}
	}
	long total = atomic_load(&diskBytes);
	long length = (long)data.length;
	do {
		if (length > TOTAL_DISK_LIMIT - total) {
			return ERROR_SPOOL_LIMIT;
		}
	} while (!atomic_compare_exchange_weak(&diskBytes, &total, total + length));
	raiseTo(&peakDiskBytes, total + length);

	long offset = exchange->spoolSize;
	exchange->spoolSize += length;
	const char *bytes = data.bytes;
	while (length > 0) {
		ssize_t count = pwrite(exchange->spool, bytes, (size_t)length, offset);
		if (count < 0 && errno == EINTR) {
			continue;
		}
		if (count <= 0) {
			return ERROR_SPOOL_IO;
		}
		bytes += count;
		offset += count;
		length -= count;
	}
	return 0;
}

static void discardBody(SKHTTPExchange *exchange)
{
	[exchange->chunks removeAllObjects];
	exchange->buffered = 0;
	exchange->chunkOffset = 0;
	discardSpool(exchange);
}

static void failSpool(SKHTTPExchange *exchange, long code)
{
	exchange->spoolFailed = YES;
	exchange->errorCode = code;
	exchange->errorDomain = DOMAIN_SHUKAN;
	discardBody(exchange);
	if (ERROR_SPOOL_LIMIT == code) {
		atomic_fetch_add(&rejectedSpools, 1);
	}
}

@implementation SKHTTPDelegate

- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler
{
	(void)session;
	(void)task;
	(void)response;
	(void)request;
	completionHandler(nil); /* OkHttp follows redirects, not URLSession */
}

- (void)URLSession:(NSURLSession *)session
              dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
	SKHTTPExchange *exchange = exchangeForTask(dataTask);
	NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;

	(void)session;
	if ((nil == exchange) || (nil == http)) {
		completionHandler(NSURLSessionResponseCancel);
		return;
	}
	NSMutableArray<NSString *> *pairs = [NSMutableArray array];
	[http.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
		(void)stop;
		if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]]) {
			[pairs addObject:key];
			[pairs addObject:value];
		}
	}];
	pthread_mutex_lock(&exchange->lock);
	exchange->status = http.statusCode;
	exchange->headers = pairs;
	exchange->hadResponse = YES;
	if (AWAIT_PENDING == exchange->phase) {
		exchange->phase = AWAIT_RESPONSE;
	}
	pthread_cond_broadcast(&exchange->changed);
	pthread_mutex_unlock(&exchange->lock);
	completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data
{
	SKHTTPExchange *exchange = exchangeForTask(dataTask);

	(void)session;
	if (nil == exchange) {
		return;
	}
	pthread_mutex_lock(&exchange->lock);
	BOOL failed = NO;
	if (!exchange->closed && !exchange->spoolFailed && data.length > 0) {
		raiseTo(&largestDelivery, (long)data.length);
		// A partially read first chunk still occupies memory until it is fully consumed.
		if (exchange->spool < 0 && data.length <= MEMORY_LIMIT - exchange->buffered - exchange->chunkOffset) {
			[exchange->chunks addObject:[data copy]];
			exchange->buffered += data.length;
			raiseTo(&mostBuffered, (long)(exchange->buffered + exchange->chunkOffset));
		} else {
			int error = appendToSpool(exchange, data);
			if (error != 0) {
				failSpool(exchange, error);
				failed = YES;
			}
		}
		pthread_cond_broadcast(&exchange->changed);
	}
	pthread_mutex_unlock(&exchange->lock);
	if (failed) {
		[dataTask cancel];
	}
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
	SKHTTPExchange *exchange = exchangeForTask(task);

	(void)session;
	forgetTask(task);
	if (nil == exchange) {
		return;
	}
	pthread_mutex_lock(&exchange->lock);
	exchange->complete = YES;
	exchange->bytesSent = task.countOfBytesSent;
	if (exchange->spoolFailed) {
		/* Keep the local storage error rather than the cancellation that followed it. */
	} else if (nil != error) {
		exchange->errorCode = (long)error.code;
		exchange->errorDomain = domainKind(error.domain);
		if (AWAIT_PENDING == exchange->phase) {
			exchange->phase = AWAIT_FAILED;
		}
	} else if (AWAIT_PENDING == exchange->phase) {
		/* Finished without a response: cannot happen for HTTP, but never leave Java waiting. */
		exchange->errorCode = NSURLErrorBadServerResponse;
		exchange->errorDomain = DOMAIN_URL;
		exchange->phase = AWAIT_FAILED;
	}
	pthread_cond_broadcast(&exchange->changed);
	pthread_mutex_unlock(&exchange->lock);
}

@end

static NSURLSession *sharedSession(void)
{
	static NSURLSession *session;
	static dispatch_once_t once;

	dispatch_once(&once, ^{
		NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
		NSOperationQueue *queue = [[NSOperationQueue alloc] init];

		configuration.HTTPCookieStorage = nil;
		configuration.HTTPShouldSetCookies = NO;
		configuration.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
		configuration.URLCache = nil;
		configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
		configuration.URLCredentialStorage = nil;
		configuration.waitsForConnectivity = NO;
		queue.maxConcurrentOperationCount = 1;
		queue.name = @"shukan.http";
		exchangesByTask = [NSMutableDictionary dictionary];
		session = [NSURLSession sessionWithConfiguration:configuration
		                                        delegate:[[SKHTTPDelegate alloc] init]
		                                   delegateQueue:queue];
	});
	return session;
}

static NSString *stringFromJava(JNIEnv *env, jstring text)
{
	const jchar *chars;
	NSString *result;

	if (NULL == text) {
		return nil;
	}
	chars = (*env)->GetStringChars(env, text, NULL);
	if (NULL == chars) {
		return nil;
	}
	result = [NSString stringWithCharacters:(const unichar *)chars length:(NSUInteger)(*env)->GetStringLength(env, text)];
	(*env)->ReleaseStringChars(env, text, chars);
	return result;
}

static jstring javaFromString(JNIEnv *env, NSString *text)
{
	NSUInteger length = text.length;
	unichar *buffer = malloc((length > 0 ? length : 1) * sizeof(unichar));
	jstring result;

	if (NULL == buffer) {
		return NULL;
	}
	[text getCharacters:buffer range:NSMakeRange(0, length)];
	result = (*env)->NewString(env, (const jchar *)buffer, (jsize)length);
	free(buffer);
	return result;
}

static SKHTTPExchange *fromHandle(jlong handle)
{
	return (__bridge SKHTTPExchange *)(void *)(intptr_t)handle;
}


static jboolean JNICALL httpAvailable(JNIEnv *env, jclass natives)
{
	(void)env;
	(void)natives;
	return JNI_TRUE;
}

/// Leave HTTP proxies and PAC decisions to Java. This inspects settings without evaluating or
/// fetching a PAC file. The native session can still observe a later change in network settings.
static BOOL usesSystemProxy(NSURL *url)
{
	NSDictionary *settings = CFBridgingRelease(CFNetworkCopySystemProxySettings());
	if (nil == settings) {
		return NO;
	}
	NSArray<NSDictionary *> *proxies = CFBridgingRelease(
		CFNetworkCopyProxiesForURL((__bridge CFURLRef)url, (__bridge CFDictionaryRef)settings));
	return proxies.count != 1 ||
	       ![proxies.firstObject[(__bridge NSString *)kCFProxyTypeKey] isEqual:(__bridge NSString *)kCFProxyTypeNone];
}

/// The address byte for byte. OkHttp has already encoded what needs it and leaves characters such as "["
/// or "|" in a query alone; URLWithString would encode those, and a "%" that starts no escape, once more.
static NSURL *urlAsWritten(NSString *address)
{
	NSData *bytes = [address dataUsingEncoding:NSUTF8StringEncoding];

	return (nil != bytes) ? [NSURL URLWithDataRepresentation:bytes relativeToURL:nil] : nil;
}

/// Starts one exchange. headers holds name, value pairs. Returns 0 (and starts nothing) if URLSession
/// cannot express the request or its route, so Java sends it itself.
static jlong JNICALL httpStart(JNIEnv *env, jclass natives, jstring url, jstring method, jobjectArray headers,
                               jint timeoutMillis)
{
	@autoreleasepool {
		NSString *address = stringFromJava(env, url);
		NSString *verb = stringFromJava(env, method);
		NSURL *location = urlAsWritten(address);
		NSMutableURLRequest *request;
		SKHTTPExchange *exchange;
		NSURLSession *session;
		jsize count;

		(void)natives;
		if ((nil == location) || (nil == verb) || (*env)->ExceptionCheck(env) || usesSystemProxy(location)) {
			return 0;
		}
		request = [NSMutableURLRequest requestWithURL:location];
		request.HTTPMethod = verb;
		request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
		request.HTTPShouldHandleCookies = NO;
		request.timeoutInterval = (timeoutMillis > 0) ? (NSTimeInterval)timeoutMillis / 1000.0 : 365.0 * 24 * 3600;
		count = (NULL != headers) ? (*env)->GetArrayLength(env, headers) : 0;
		for (jsize index = 0; index + 1 < count; index += 2) {
			jstring name = (jstring)(*env)->GetObjectArrayElement(env, headers, index);
			jstring value = (jstring)(*env)->GetObjectArrayElement(env, headers, index + 1);
			NSString *field = stringFromJava(env, name);
			NSString *text = stringFromJava(env, value);

			if ((nil != field) && (nil != text)) {
				[request addValue:text forHTTPHeaderField:field];
			}
			(*env)->DeleteLocalRef(env, name);
			(*env)->DeleteLocalRef(env, value);
		}
		if ((*env)->ExceptionCheck(env)) {
			return 0;
		}
		session = sharedSession();
		exchange = [[SKHTTPExchange alloc] init];
		exchange.task = [session dataTaskWithRequest:request];
		pthread_mutex_lock(&exchangesLock);
		exchangesByTask[@(exchange.task.taskIdentifier)] = exchange;
		pthread_mutex_unlock(&exchangesLock);
		[exchange.task resume];
		return (jlong)(intptr_t)CFBridgingRetain(exchange);
	}
}

/// Waits up to waitMillis for the response head or a failure.
static jint JNICALL httpAwait(JNIEnv *env, jclass natives, jlong handle, jint waitMillis)
{
	SKHTTPExchange *exchange = fromHandle(handle);
	struct timespec until;
	int phase;

	(void)env;
	(void)natives;
	deadline(&until, waitMillis);
	pthread_mutex_lock(&exchange->lock);
	while (AWAIT_PENDING == exchange->phase) {
		if (0 != pthread_cond_timedwait(&exchange->changed, &exchange->lock, &until)) {
			break;
		}
	}
	phase = exchange->phase;
	pthread_mutex_unlock(&exchange->lock);
	return phase;
}

static jint JNICALL httpStatus(JNIEnv *env, jclass natives, jlong handle)
{
	SKHTTPExchange *exchange = fromHandle(handle);
	jint status;

	(void)env;
	(void)natives;
	pthread_mutex_lock(&exchange->lock);
	status = (jint)exchange->status;
	pthread_mutex_unlock(&exchange->lock);
	return status;
}

static jobjectArray JNICALL httpHeaders(JNIEnv *env, jclass natives, jlong handle)
{
	SKHTTPExchange *exchange = fromHandle(handle);
	NSArray<NSString *> *pairs;
	jclass stringClass;
	jobjectArray result;

	(void)natives;
	pthread_mutex_lock(&exchange->lock);
	pairs = exchange->headers;
	pthread_mutex_unlock(&exchange->lock);
	stringClass = (*env)->FindClass(env, "java/lang/String");
	if (NULL == stringClass) {
		return NULL;
	}
	result = (*env)->NewObjectArray(env, (jsize)pairs.count, stringClass, NULL);
	for (NSUInteger index = 0; (NULL != result) && (index < pairs.count); index++) {
		jstring text = javaFromString(env, pairs[index]);

		if (NULL == text) {
			return NULL;
		}
		(*env)->SetObjectArrayElement(env, result, (jsize)index, text);
		(*env)->DeleteLocalRef(env, text);
	}
	(*env)->DeleteLocalRef(env, stringClass);
	return result;
}

/// [error code, domain (DOMAIN_*), body bytes sent, 1 if a response head arrived].
static jlongArray JNICALL httpFailure(JNIEnv *env, jclass natives, jlong handle)
{
	SKHTTPExchange *exchange = fromHandle(handle);
	jlong values[4];
	jlongArray result;

	(void)natives;
	pthread_mutex_lock(&exchange->lock);
	values[0] = exchange->errorCode;
	values[1] = exchange->errorDomain;
	values[2] = exchange->bytesSent;
	values[3] = exchange->hadResponse ? 1 : 0;
	pthread_mutex_unlock(&exchange->lock);
	result = (*env)->NewLongArray(env, 4);
	if (NULL != result) {
		(*env)->SetLongArrayRegion(env, result, 0, 4, values);
	}
	return result;
}

/// Copies up to length body bytes into buffer[offset...], waiting up to waitMillis for some.
static jint JNICALL httpRead(JNIEnv *env, jclass natives, jlong handle, jbyteArray buffer, jint offset, jint length,
                             jint waitMillis)
{
	SKHTTPExchange *exchange = fromHandle(handle);
	struct timespec until;
	jint copied = 0;

	(void)natives;
	deadline(&until, waitMillis);
	pthread_mutex_lock(&exchange->lock);
	while (0 == exchange->buffered && exchange->spool < 0 && !exchange->complete && !exchange->spoolFailed) {
		if (0 != pthread_cond_timedwait(&exchange->changed, &exchange->lock, &until)) {
			break;
		}
	}
	while ((copied < length) && (exchange->chunks.count > 0)) {
		NSData *chunk = exchange->chunks[0];
		size_t available = chunk.length - exchange->chunkOffset;
		size_t take = ((size_t)(length - copied) < available) ? (size_t)(length - copied) : available;

		(*env)->SetByteArrayRegion(env, buffer, offset + copied, (jsize)take,
		                           (const jbyte *)chunk.bytes + exchange->chunkOffset);
		copied += (jint)take;
		exchange->chunkOffset += take;
		exchange->buffered -= take;
		if (exchange->chunkOffset == chunk.length) {
			[exchange->chunks removeObjectAtIndex:0];
			exchange->chunkOffset = 0;
		}
	}
	BOOL failed = NO;
	if (copied == 0 && exchange->spool >= 0) {
		jbyte bytes[64 * 1024];
		long available = exchange->spoolSize - exchange->spoolOffset;
		size_t take = (size_t)MIN(available, MIN(length, (jint)sizeof(bytes)));
		ssize_t count;
		do {
			count = pread(exchange->spool, bytes, take, exchange->spoolOffset);
		} while (count < 0 && errno == EINTR);
		if (count > 0) {
			(*env)->SetByteArrayRegion(env, buffer, offset, (jsize)count, bytes);
			copied = (jint)count;
			exchange->spoolOffset += count;
			if (exchange->spoolOffset == exchange->spoolSize) {
				discardSpool(exchange);
			}
		} else {
			failSpool(exchange, ERROR_SPOOL_IO);
			failed = YES;
		}
	}
	if (copied == 0 && (exchange->complete || exchange->spoolFailed)) {
		copied = (exchange->errorDomain != DOMAIN_NONE) ? READ_FAILED : READ_END;
	}
	pthread_mutex_unlock(&exchange->lock);
	if (failed) {
		[exchange.task cancel];
	}
	return copied;
}

static void JNICALL httpCancel(JNIEnv *env, jclass natives, jlong handle)
{
	(void)env;
	(void)natives;
	[fromHandle(handle).task cancel];
}

/// Cancels the task if it is still running and releases the handle. The handle is invalid afterwards.
static void JNICALL httpClose(JNIEnv *env, jclass natives, jlong handle)
{
	SKHTTPExchange *exchange = (SKHTTPExchange *)CFBridgingRelease((CFTypeRef)(intptr_t)handle);
	BOOL running;

	(void)env;
	(void)natives;
	pthread_mutex_lock(&exchange->lock);
	exchange->closed = YES;
	pthread_cond_broadcast(&exchange->changed);
	running = !exchange->complete;
	discardBody(exchange);
	pthread_mutex_unlock(&exchange->lock);
	if (running) {
		[exchange.task cancel];
	}
}

/// [live exchanges, peak memory for one exchange, largest delivery, disk limit failures,
/// disk bytes reserved now, peak disk reservation for all exchanges]. Called by tests.
static jlongArray JNICALL httpStats(JNIEnv *env, jclass natives)
{
	jlong values[] = {
		atomic_load(&liveExchanges), atomic_exchange(&mostBuffered, 0),
		atomic_exchange(&largestDelivery, 0), atomic_load(&rejectedSpools),
		atomic_load(&diskBytes), atomic_exchange(&peakDiskBytes, 0),
	};
	jsize count = (jsize)(sizeof(values) / sizeof(values[0]));
	jlongArray result = (*env)->NewLongArray(env, count);

	(void)natives;
	if (NULL != result) {
		(*env)->SetLongArrayRegion(env, result, 0, count, values);
	}
	return result;
}

/// The probe samples its own process footprint, including Java and native allocations.
static jlong JNICALL httpProcessFootprint(JNIEnv *env, jclass natives)
{
	task_vm_info_data_t info;
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;

	(void)env;
	(void)natives;
	if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS ||
	    count < TASK_VM_INFO_REV1_COUNT) {
		return -1;
	}
	return (jlong)info.phys_footprint;
}

int shukan_http_register(JNIEnv *env, jclass natives)
{
	static const JNINativeMethod methods[] = {
		{ "httpAvailable", "()Z", (void *)httpAvailable },
		{ "httpStart", "(Ljava/lang/String;Ljava/lang/String;[Ljava/lang/String;I)J", (void *)httpStart },
		{ "httpAwait", "(JI)I", (void *)httpAwait },
		{ "httpStatus", "(J)I", (void *)httpStatus },
		{ "httpHeaders", "(J)[Ljava/lang/String;", (void *)httpHeaders },
		{ "httpFailure", "(J)[J", (void *)httpFailure },
		{ "httpRead", "(J[BIII)I", (void *)httpRead },
		{ "httpCancel", "(J)V", (void *)httpCancel },
		{ "httpClose", "(J)V", (void *)httpClose },
		{ "httpStats", "()[J", (void *)httpStats },
		{ "httpProcessFootprint", "()J", (void *)httpProcessFootprint },
	};

	return (0 == (*env)->RegisterNatives(env, natives, methods, sizeof(methods) / sizeof(methods[0]))) ? 0 : -1;
}
