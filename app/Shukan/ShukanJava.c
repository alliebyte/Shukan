//
//  ShukanJava.c
//  Shukan
//

#include "ShukanJava.h"
#include "Natives/ShukanNatives.h"

#include <errno.h>
#include <jni.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define JAVA_THREAD_STACK_SIZE (16 * 1024 * 1024)
#define MAX_OPTIONS 24
#define OPTION_SPACE 32768

/// What the starting thread tells the caller. There is one VM per process, so one request.
static struct {
	const char *javaHome;
	const char *classPath;
	const char *tmpDir;
	const char *homeDir;
	char *report;
	size_t reportSize;
	size_t reportLength;
	int status;
	int started;
	int finished;
	pthread_mutex_t lock;
	pthread_cond_t finishedCondition;
} request = {
	.lock = PTHREAD_MUTEX_INITIALIZER,
	.finishedCondition = PTHREAD_COND_INITIALIZER,
};

/// Work handed to the VM's thread. A JNI environment belongs to one thread, so everything
/// that calls into Java runs there. Callers take `callerLock` for the whole job, so there is
/// at most one job at a time; `jobLock` protects the hand-over.
typedef void (*JavaJob)(JNIEnv *env);

static struct {
	JavaJob pending;
	int done;
	int ready;
	pthread_mutex_t callerLock;
	pthread_mutex_t jobLock;
	pthread_cond_t jobAvailable;
	pthread_cond_t jobFinished;
} jobs = {
	.callerLock = PTHREAD_MUTEX_INITIALIZER,
	.jobLock = PTHREAD_MUTEX_INITIALIZER,
	.jobAvailable = PTHREAD_COND_INITIALIZER,
	.jobFinished = PTHREAD_COND_INITIALIZER,
};

static JavaVM *virtualMachine;

static void startBridgeWorkers(JNIEnv *env);

static void appendReport(const char *format, ...)
{
	va_list arguments;
	size_t room = request.reportSize - request.reportLength;

	if (room <= 1) {
		return;
	}
	va_start(arguments, format);
	int written = vsnprintf(request.report + request.reportLength, room, format, arguments);
	va_end(arguments);
	if (written > 0) {
		request.reportLength += ((size_t)written < room) ? (size_t)written : (room - 1);
	}
}

static double millisecondsSince(const struct timespec *start)
{
	struct timespec now;

	clock_gettime(CLOCK_MONOTONIC, &now);
	return (now.tv_sec - start->tv_sec) * 1000.0 + (now.tv_nsec - start->tv_nsec) / 1e6;
}

/// Appends "label: value" for a Java system property.
static void appendProperty(JNIEnv *env, jclass system, jmethodID getProperty,
                           const char *label, const char *name)
{
	jstring key = (*env)->NewStringUTF(env, name);
	jstring value = (jstring)(*env)->CallStaticObjectMethod(env, system, getProperty, key);

	(*env)->DeleteLocalRef(env, key);
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		appendReport("%s: (exception)\n", label);
	} else if (NULL == value) {
		appendReport("%s: (not set)\n", label);
	} else {
		const char *text = (*env)->GetStringUTFChars(env, value, NULL);
		appendReport("%s: %s\n", label, (NULL != text) ? text : "(unreadable)");
		if (NULL != text) {
			(*env)->ReleaseStringUTFChars(env, value, text);
		}
		(*env)->DeleteLocalRef(env, value);
	}
}

static void describeVM(JNIEnv *env)
{
	jclass system = (*env)->FindClass(env, "java/lang/System");
	jmethodID getProperty = (NULL != system)
		? (*env)->GetStaticMethodID(env, system, "getProperty", "(Ljava/lang/String;)Ljava/lang/String;")
		: NULL;

	if ((NULL == system) || (NULL == getProperty)) {
		(*env)->ExceptionClear(env);
		appendReport("java.lang.System.getProperty not found\n");
		return;
	}
	appendProperty(env, system, getProperty, "vm", "java.vm.name");
	appendProperty(env, system, getProperty, "vm version", "java.vm.version");
	appendProperty(env, system, getProperty, "java", "java.version");
	appendProperty(env, system, getProperty, "arch", "os.arch");
	appendProperty(env, system, getProperty, "home", "java.home");
}

/* Set by shukan_java_use_urlsession before the VM starts; read once by the VM's thread. */
static volatile int urlSessionTransport;

void shukan_java_use_urlsession(int enabled)
{
	urlSessionTransport = (0 != enabled);
}

/// The VM's thread: creates the VM, tells the caller how that went, then takes jobs for good.
static void *javaThread(void *unused)
{
	JavaVMOption options[MAX_OPTIONS];
	char text[OPTION_SPACE];     /* the options one after another: this stack lives as long as the VM */
	size_t used = 0;
	JavaVMInitArgs arguments;
	JNIEnv *env = NULL;
	struct timespec start;
	int count = 0;
	int optionsTooLong = 0;
	char classCache[1100];
	int folderLength;
	jint result;

	clock_gettime(CLOCK_MONOTONIC, &start);

	/* An option that does not fit would be cut off silently (a class path with its last
	 * jars missing, for instance), so it is an error instead. */
#define OPTION(...) do { \
		int written = snprintf(text + used, sizeof(text) - used, __VA_ARGS__); \
		if ((written < 0) || ((size_t)written >= sizeof(text) - used) || (count == MAX_OPTIONS)) { \
			optionsTooLong = 1; \
		} else { \
			options[count].optionString = text + used; \
			options[count].extraInfo = NULL; \
			count++; \
			used += (size_t)written + 1; \
		} \
	} while (0)

	OPTION("-Djava.home=%s", request.javaHome);
	OPTION("-Djava.class.path=%s", request.classPath);
	OPTION("-Dsun.boot.library.path=%s/lib", request.javaHome);
	OPTION("-Djava.library.path=%s/lib", request.javaHome);
	OPTION("-Djava.io.tmpdir=%s", request.tmpDir);
	OPTION("-Duser.home=%s", request.homeDir);
	OPTION("-Dfile.encoding=UTF-8");
	OPTION("-Dsun.jnu.encoding=UTF-8");
	OPTION("-Dcom.ibm.tools.attach.enable=no");
	OPTION("-Djdk.nativeCrypto=false"); /* OpenJ9 would search for OpenSSL, which iOS does not have */
	if (urlSessionTransport) {
		/* Experimental: the host's OkHttp client sends its exchanges through URLSession
		 * (Natives/ShukanHTTP.m). Off unless shukan_java_use_urlsession asked for it. */
		OPTION("-Dshukan.httpTransport=urlsession");
	}
	OPTION("-Xint");              /* interpreter only: there is no JIT on iOS */
	/* The classes the app usually needs, already parsed (runtime/56-class-cache.sh). The VM only reads the
	 * file. If it is missing or does not fit this VM, every class comes from the jars. */
	folderLength = (int)(strrchr(request.javaHome, '/') - request.javaHome);
	snprintf(classCache, sizeof(classCache), "%.*s/host/classes", folderLength, request.javaHome);
	if (0 == access(classCache, R_OK)) {
		OPTION("-Dj9shr.root=%.*s", folderLength, request.javaHome);
		OPTION("-Xshareclasses:name=shukan,cacheDir=%s,readonly,nonfatal,silent", classCache);
	} else {
		OPTION("-Xshareclasses:none");
	}
	OPTION("-Xdump:none");         /* no core, heap or thread dump files */
	OPTION("-Xrs");                /* leave signal handling to iOS where possible */
	OPTION("-Xmx512m");
	OPTION("-Xmnx4m");             /* the part for new objects; more made nothing faster */
	OPTION("-Xgcthreads1");        /* more threads only cost memory and CPU time with heaps this small */
	OPTION("-Xgc:globalMaximumContraction=100"); /* shrink the heap at once after page images, not 5% at a time */
	OPTION("-XX:+IdleTuningGcOnIdle"); /* System.gc() gives free memory back; the host calls it when idle */
#undef OPTION

	arguments.version = JNI_VERSION_1_8;
	arguments.nOptions = count;
	arguments.options = options;
	arguments.ignoreUnrecognized = JNI_TRUE;

	result = optionsTooLong ? JNI_ERR : JNI_CreateJavaVM(&virtualMachine, (void **)&env, &arguments);

	pthread_mutex_lock(&request.lock);
	if (JNI_OK != result) {
		request.status = (int)result;
		if (optionsTooLong) {
			appendReport("more than %d VM options, or more than %d characters (the class path?)\n",
			             MAX_OPTIONS, OPTION_SPACE);
		} else {
			appendReport("JNI_CreateJavaVM failed with code %d\n", (int)result);
		}
	} else {
		request.status = 0;
		appendReport("started in %.0f ms\n", millisecondsSince(&start));
		describeVM(env);
		/* Images, text and JavaScript for the Android stand-ins (shukan.host.natives.Natives). */
		appendReport("natives: %s\n", (0 == shukan_natives_register(env)) ? "registered" : "not registered");
		appendReport("http transport: %s\n", urlSessionTransport ? "urlsession (experimental)" : "java");
		startBridgeWorkers(env);
	}
	request.finished = 1;
	pthread_cond_broadcast(&request.finishedCondition);
	pthread_mutex_unlock(&request.lock);

	if (JNI_OK != result) {
		return NULL;
	}

	pthread_mutex_lock(&jobs.jobLock);
	jobs.ready = 1;
	for (;;) {
		while (NULL == jobs.pending) {
			pthread_cond_wait(&jobs.jobAvailable, &jobs.jobLock);
		}
		JavaJob job = jobs.pending;
		pthread_mutex_unlock(&jobs.jobLock);
		job(env);
		pthread_mutex_lock(&jobs.jobLock);
		jobs.pending = NULL;
		jobs.done = 1;
		pthread_cond_broadcast(&jobs.jobFinished);
	}
	return NULL;
}

/// Runs `job` on the VM's thread and waits for it. Returns 0, or -1 if there is no VM.
static int runOnJavaThread(JavaJob job)
{
	pthread_mutex_lock(&jobs.callerLock);
	pthread_mutex_lock(&jobs.jobLock);
	if (!jobs.ready) {
		pthread_mutex_unlock(&jobs.jobLock);
		pthread_mutex_unlock(&jobs.callerLock);
		return -1;
	}
	jobs.done = 0;
	jobs.pending = job;
	pthread_cond_signal(&jobs.jobAvailable);
	while (!jobs.done) {
		pthread_cond_wait(&jobs.jobFinished, &jobs.jobLock);
	}
	pthread_mutex_unlock(&jobs.jobLock);
	pthread_mutex_unlock(&jobs.callerLock);
	return 0;
}

static void collectGarbage(JNIEnv *env)
{
	jclass system = (*env)->FindClass(env, "java/lang/System");
	jmethodID gc = (NULL != system) ? (*env)->GetStaticMethodID(env, system, "gc", "()V") : NULL;

	if (NULL != gc) {
		(*env)->CallStaticVoidMethod(env, system, gc);
	}
	(*env)->ExceptionClear(env);
	(*env)->DeleteLocalRef(env, system);
}

void shukan_java_release_memory(void)
{
	if (0 == runOnJavaThread(collectGarbage)) {
		malloc_zone_pressure_relief(NULL, 0);
	}
}


/* ---------------------------------------------------------------------------------------------
 * The bridge: shukan.host.Bridge.callUtf8(byte[]) -> byte[]  (docs/bridge-contract.md section 2)
 *
 * Calls may overlap, so they do not go through the single job thread above. A pool of worker
 * threads is attached to the VM; each takes a request from a queue, calls into Java and hands the
 * answer to the caller's function. The workers only wait: the host runs the extension's code on
 * its own threads. So a few calls to a site that does not answer must not use them all up: the
 * pool grows while calls are waiting, and the added workers end when there is nothing to do.
 * `host.cancel` has a worker and a queue of its own, so it is served even when every general
 * worker is busy with a slow call.
 * ------------------------------------------------------------------------------------------- */

#define BRIDGE_WORKERS 4        /* always there */
#define BRIDGE_WORKERS_MOST 24
#define BRIDGE_WORKER_IDLE_SECONDS 20 /* how long an added worker stays without work */
#define BRIDGE_WORKER_STACK_SIZE (8 * 1024 * 1024)

typedef struct BridgeCall {
	char *request;
	size_t requestLength;
	char *response;
	int status;
	ShukanJavaAnswer answered;
	void *context;
	struct BridgeCall *next;
} BridgeCall;

typedef struct {
	const char *name;
	int least, most; /* workers */
	pthread_mutex_t lock;
	pthread_cond_t available;
	BridgeCall *head;
	BridgeCall *tail;
	int waiting; /* calls in the queue */
	int workers, idle;
} BridgeQueue;

static BridgeQueue generalQueue = { "shukan-bridge", BRIDGE_WORKERS, BRIDGE_WORKERS_MOST, PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER };
static BridgeQueue controlQueue = { "shukan-control", 1, 1, PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER };
static jclass bridgeClass;
static jmethodID bridgeCallMethod;
static volatile int bridgeReady;

/// A response document for a failure of the glue itself, in the contract's error format.
static char *glueError(const char *message)
{
	const char *prefix = "{\"error\":{\"code\":\"internal\",\"message\":\"";
	const char *suffix = "\"}}";
	size_t size = strlen(prefix) + (2 * strlen(message)) + strlen(suffix) + 1;
	char *text = malloc(size);
	char *cursor;

	if (NULL == text) {
		return NULL;
	}
	cursor = stpcpy(text, prefix);
	for (; '\0' != *message; message++) {
		if (('"' == *message) || ('\\' == *message)) {
			*cursor++ = '\\';
			*cursor++ = *message;
		} else if ((unsigned char)*message < 0x20) {
			*cursor++ = ' ';
		} else {
			*cursor++ = *message;
		}
	}
	strcpy(cursor, suffix);
	return text;
}

/// Calls Bridge.callUtf8 for one request on a worker thread. Sets `status` and `response`.
static void runBridgeCall(JNIEnv *env, BridgeCall *call)
{
	jbyteArray input = (*env)->NewByteArray(env, (jsize)call->requestLength);
	jbyteArray output;

	call->status = -1;
	call->response = NULL;
	if (NULL == input) {
		(*env)->ExceptionClear(env);
		call->response = glueError("could not allocate the request in the Java VM");
		return;
	}
	(*env)->SetByteArrayRegion(env, input, 0, (jsize)call->requestLength, (const jbyte *)call->request);
	output = (jbyteArray)(*env)->CallStaticObjectMethod(env, bridgeClass, bridgeCallMethod, input);
	(*env)->DeleteLocalRef(env, input);
	if ((*env)->ExceptionCheck(env)) {
		/* Bridge.call catches everything, so this is a VM-level failure such as running out of memory. */
		(*env)->ExceptionClear(env);
		call->response = glueError("the Java call threw an exception that the host did not catch");
		return;
	}
	if (NULL == output) {
		call->response = glueError("the Java call returned nothing");
		return;
	}
	{
		jsize length = (*env)->GetArrayLength(env, output);
		char *text = malloc((size_t)length + 1);

		if (NULL == text) {
			call->response = glueError("not enough memory for the answer");
		} else {
			(*env)->GetByteArrayRegion(env, output, 0, length, (jbyte *)text);
			text[length] = '\0';
			call->response = text;
			call->status = 0;
		}
	}
	(*env)->DeleteLocalRef(env, output);
}

static void *bridgeWorker(void *argument)
{
	BridgeQueue *queue = (BridgeQueue *)argument;
	JNIEnv *env = NULL;

	pthread_setname_np(queue->name);
	if (JNI_OK != (*virtualMachine)->AttachCurrentThread(virtualMachine, (void **)&env, NULL)) {
		pthread_mutex_lock(&queue->lock);
		queue->workers--;
		pthread_mutex_unlock(&queue->lock);
		return NULL;
	}
	for (;;) {
		BridgeCall *call;
		int timedOut = 0;

		pthread_mutex_lock(&queue->lock);
		queue->idle++;
		while ((NULL == queue->head) && !(timedOut && (queue->workers > queue->least))) {
			struct timespec limit = { BRIDGE_WORKER_IDLE_SECONDS, 0 };

			if (queue->workers > queue->least) {
				timedOut = (ETIMEDOUT == pthread_cond_timedwait_relative_np(&queue->available, &queue->lock, &limit));
			} else {
				pthread_cond_wait(&queue->available, &queue->lock);
			}
		}
		queue->idle--;
		if (NULL == queue->head) {
			queue->workers--;
			pthread_mutex_unlock(&queue->lock);
			break;
		}
		queue->waiting--;
		call = queue->head;
		queue->head = call->next;
		if (NULL == queue->head) {
			queue->tail = NULL;
		}
		pthread_mutex_unlock(&queue->lock);

		runBridgeCall(env, call);

		call->answered(call->context, call->status, call->response);
		free(call->request);
		free(call);
	}
	(*virtualMachine)->DetachCurrentThread(virtualMachine);
	return NULL;
}

/// Starts one more worker for [queue], whose lock is held. Returns whether it did.
static int addWorker(BridgeQueue *queue)
{
	pthread_attr_t attributes;
	pthread_t thread;
	int status;

	pthread_attr_init(&attributes);
	pthread_attr_setstacksize(&attributes, BRIDGE_WORKER_STACK_SIZE);
	pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
	status = pthread_create(&thread, &attributes, bridgeWorker, queue);
	pthread_attr_destroy(&attributes);
	if (0 != status) {
		return 0;
	}
	queue->workers++;
	return 1;
}

/// On the VM's thread, once the VM is up: finds the host's entry point and starts the workers.
/// Leaves the bridge unavailable (and says why in the report) if the host is not on the class path.
static void startBridgeWorkers(JNIEnv *env)
{
	jclass local = (*env)->FindClass(env, "shukan/host/Bridge");
	BridgeQueue *queues[] = { &generalQueue, &controlQueue };
	int started = 0;
	int i;

	if (NULL == local) {
		(*env)->ExceptionClear(env);
		appendReport("bridge: shukan.host.Bridge is not on the class path\n");
		return;
	}
	bridgeClass = (jclass)(*env)->NewGlobalRef(env, local);
	(*env)->DeleteLocalRef(env, local);
	bridgeCallMethod = (*env)->GetStaticMethodID(env, bridgeClass, "callUtf8", "([B)[B");
	if (NULL == bridgeCallMethod) {
		(*env)->ExceptionClear(env);
		appendReport("bridge: shukan.host.Bridge.callUtf8 not found\n");
		return;
	}
	for (i = 0; i < 2; i++) {
		pthread_mutex_lock(&queues[i]->lock);
		while ((queues[i]->workers < queues[i]->least) && addWorker(queues[i])) {
			started++;
		}
		pthread_mutex_unlock(&queues[i]->lock);
	}
	bridgeReady = (started == BRIDGE_WORKERS + 1);
	appendReport("bridge: %d workers%s\n", started, bridgeReady ? "" : " (not all started)");
}

void shukan_java_call_async(const char *request, int control, ShukanJavaAnswer answered, void *context)
{
	BridgeQueue *queue = control ? &controlQueue : &generalQueue;
	BridgeCall *call;

	if ((NULL == request) || !bridgeReady) {
		answered(context, -1, glueError(bridgeReady ? "no request" : "the Java VM or the host is not running"));
		return;
	}
	call = calloc(1, sizeof(*call));
	if ((NULL == call) || (NULL == (call->request = strdup(request)))) {
		free(call);
		answered(context, -1, glueError("not enough memory for the request"));
		return;
	}
	call->requestLength = strlen(request);
	call->answered = answered;
	call->context = context;

	pthread_mutex_lock(&queue->lock);
	if (NULL == queue->tail) {
		queue->head = call;
	} else {
		queue->tail->next = call;
	}
	queue->tail = call;
	queue->waiting++;
	if ((queue->waiting > queue->idle) && (queue->workers < queue->most)) {
		addWorker(queue); /* if it fails, a present worker takes the call later */
	}
	pthread_cond_signal(&queue->available);
	pthread_mutex_unlock(&queue->lock);
}

typedef struct {
	pthread_mutex_t lock;
	pthread_cond_t finished;
	int done, status;
	char *response;
} WaitingCaller;

static void wakeCaller(void *context, int status, char *response)
{
	WaitingCaller *caller = context;

	pthread_mutex_lock(&caller->lock);
	caller->status = status;
	caller->response = response;
	caller->done = 1;
	pthread_cond_signal(&caller->finished);
	pthread_mutex_unlock(&caller->lock);
}

int shukan_java_call(const char *request, int control, char **response)
{
	WaitingCaller caller = { PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, 0, 0, NULL };

	shukan_java_call_async(request, control, wakeCaller, &caller);
	pthread_mutex_lock(&caller.lock);
	while (!caller.done) {
		pthread_cond_wait(&caller.finished, &caller.lock);
	}
	pthread_mutex_unlock(&caller.lock);
	pthread_cond_destroy(&caller.finished);
	pthread_mutex_destroy(&caller.lock);

	*response = caller.response;
	return caller.status;
}

void shukan_java_free(char *text)
{
	free(text);
}

int shukan_java_start(const char *javaHome, const char *classPath,
                      const char *tmpDir, const char *homeDir,
                      char *report, size_t reportSize)
{
	pthread_attr_t attributes;
	pthread_t thread;
	int status;

	if ((NULL == report) || (reportSize < 2)) {
		return -1;
	}
	report[0] = '\0';

	pthread_mutex_lock(&request.lock);
	if (request.started) {
		snprintf(report, reportSize, "the Java VM was already started\n");
		pthread_mutex_unlock(&request.lock);
		return -1;
	}
	request.started = 1;
	request.javaHome = javaHome;
	request.classPath = classPath;
	request.tmpDir = tmpDir;
	request.homeDir = homeDir;
	request.report = report;
	request.reportSize = reportSize;
	request.reportLength = 0;
	pthread_mutex_unlock(&request.lock);

	pthread_attr_init(&attributes);
	pthread_attr_setstacksize(&attributes, JAVA_THREAD_STACK_SIZE);
	status = pthread_create(&thread, &attributes, javaThread, NULL);
	pthread_attr_destroy(&attributes);
	if (0 != status) {
		snprintf(report, reportSize, "could not create the Java thread (error %d)\n", status);
		return -1;
	}
	pthread_detach(thread);

	pthread_mutex_lock(&request.lock);
	while (!request.finished) {
		pthread_cond_wait(&request.finishedCondition, &request.lock);
	}
	status = request.status;
	pthread_mutex_unlock(&request.lock);
	return status;
}

#define MAX_CALL_ARGUMENTS 4

/// The inputs and outputs of the call being made on the VM's thread, shared with that
/// thread. `lock` lets one caller at a time own them from setting the inputs to reading
/// the result.
static struct {
	pthread_mutex_t lock;
	const char *className;
	const char *methodName;
	const char *arguments[MAX_CALL_ARGUMENTS];
	int argumentCount;
	char *output;
	size_t outputSize;
	int result;
} call = {
	.lock = PTHREAD_MUTEX_INITIALIZER,
};

/// Writes "<ClassName>: <message>" for a pending Java exception into the call's output.
static void describePendingException(JNIEnv *env, const char *what)
{
	jthrowable exception = (*env)->ExceptionOccurred(env);

	(*env)->ExceptionDescribe(env);
	(*env)->ExceptionClear(env);
	snprintf(call.output, call.outputSize, "%s threw an exception", what);
	if (NULL != exception) {
		jclass throwable = (*env)->FindClass(env, "java/lang/Throwable");
		jmethodID toString = (NULL != throwable)
			? (*env)->GetMethodID(env, throwable, "toString", "()Ljava/lang/String;")
			: NULL;

		if (NULL != toString) {
			jstring text = (jstring)(*env)->CallObjectMethod(env, exception, toString);

			if (!(*env)->ExceptionCheck(env) && (NULL != text)) {
				const char *utf = (*env)->GetStringUTFChars(env, text, NULL);

				if (NULL != utf) {
					snprintf(call.output, call.outputSize, "%s threw %s", what, utf);
					(*env)->ReleaseStringUTFChars(env, text, utf);
				}
			}
			(*env)->ExceptionClear(env);
		}
	}
}

/// Calls the static method `className.methodName(String, ...) -> String` described in `call`.
static void callJob(JNIEnv *env)
{
	char signature[8 + (MAX_CALL_ARGUMENTS * 18) + 20];
	char what[256];
	jvalue values[MAX_CALL_ARGUMENTS];
	jstring created[MAX_CALL_ARGUMENTS];
	jclass target;
	jmethodID method;
	jstring answer;
	int i;

	call.result = -1;
	snprintf(what, sizeof(what), "%s.%s", call.className, call.methodName);
	strcpy(signature, "(");
	for (i = 0; i < call.argumentCount; i++) {
		strcat(signature, "Ljava/lang/String;");
	}
	strcat(signature, ")Ljava/lang/String;");

	target = (*env)->FindClass(env, call.className);
	method = (NULL != target) ? (*env)->GetStaticMethodID(env, target, call.methodName, signature) : NULL;
	if (NULL == method) {
		(*env)->ExceptionClear(env);
		snprintf(call.output, call.outputSize, "%s not found on the class path\n", what);
		return;
	}
	for (i = 0; i < call.argumentCount; i++) {
		created[i] = (*env)->NewStringUTF(env, call.arguments[i]);
		values[i].l = created[i];
	}
	answer = (jstring)(*env)->CallStaticObjectMethodA(env, target, method, values);
	for (i = 0; i < call.argumentCount; i++) {
		(*env)->DeleteLocalRef(env, created[i]);
	}
	if ((*env)->ExceptionCheck(env)) {
		describePendingException(env, what);
		return;
	}
	if (NULL == answer) {
		snprintf(call.output, call.outputSize, "%s returned null\n", what);
		return;
	}
	{
		const char *text = (*env)->GetStringUTFChars(env, answer, NULL);

		if (NULL == text) {
			snprintf(call.output, call.outputSize, "could not read the answer of %s\n", what);
		} else {
			snprintf(call.output, call.outputSize, "%s", text);
			call.result = 0;
			(*env)->ReleaseStringUTFChars(env, answer, text);
		}
	}
	(*env)->DeleteLocalRef(env, answer);
}

/// Calls `className.methodName(String...) -> String` on the VM's thread. Returns 0 and the
/// answer in `output`, or -1 and a message in `output`.
static int callStaticString(const char *className, const char *methodName,
                            const char *const *arguments, int argumentCount,
                            char *output, size_t outputSize)
{
	int i;
	int result;

	if ((NULL == output) || (outputSize < 2) || (argumentCount > MAX_CALL_ARGUMENTS)) {
		return -1;
	}
	output[0] = '\0';
	pthread_mutex_lock(&call.lock);
	call.className = className;
	call.methodName = methodName;
	call.argumentCount = argumentCount;
	for (i = 0; i < argumentCount; i++) {
		call.arguments[i] = arguments[i];
	}
	call.output = output;
	call.outputSize = outputSize;
	call.result = -1;
	if (0 != runOnJavaThread(callJob)) {
		snprintf(output, outputSize, "the Java VM is not running\n");
		call.result = -1;
	}
	result = call.result;
	pthread_mutex_unlock(&call.lock);
	return result;
}

int shukan_java_selftest(const char *tmpDir, char *report, size_t reportSize)
{
	const char *arguments[1] = { tmpDir };
	int result = callStaticString("SelfTest", "run", arguments, 1, report, reportSize);

	if ((0 == result) && (NULL != strstr(report, "FAIL  "))) {
		return 1;
	}
	return result;
}

int shukan_java_run_static(const char *className, const char *methodName, const char *argument,
                           char *output, size_t outputSize)
{
	const char *arguments[1] = { argument };

	return callStaticString(className, methodName, arguments, 1, output, outputSize);
}
