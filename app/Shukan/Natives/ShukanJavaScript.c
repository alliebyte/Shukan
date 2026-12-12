//
//  ShukanJavaScript.c
//  Shukan
//
//  A JavaScript engine for the app.cash.quickjs.QuickJs stand-in, on JavaScriptCore (part of iOS
//  and macOS). Each QuickJs object owns one global context. Results are turned into Java values the
//  way QuickJs does: null or undefined -> null, boolean -> Boolean, number -> Integer when it is a
//  whole number that fits, otherwise Double, string -> String, array -> Object[] (element by
//  element), any other object -> null. A JavaScript error becomes a QuickJsException.
//

#include "ShukanNatives.h"

#include <JavaScriptCore/JavaScriptCore.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>

#define MAX_ARRAY_DEPTH 32

static void throwJava(JNIEnv *env, const char *className, const char *message)
{
	jclass failure = (*env)->FindClass(env, className);

	if (NULL != failure) {
		(*env)->ThrowNew(env, failure, message);
		(*env)->DeleteLocalRef(env, failure);
	}
}

static JSStringRef jsStringFromJava(JNIEnv *env, jstring text)
{
	const jchar *chars = (*env)->GetStringChars(env, text, NULL);
	jsize length = (*env)->GetStringLength(env, text);
	JSStringRef result;

	if (NULL == chars) {
		return NULL;
	}
	result = JSStringCreateWithCharacters((const JSChar *)chars, (size_t)length);
	(*env)->ReleaseStringChars(env, text, chars);
	return result;
}

static jstring javaStringFromJS(JNIEnv *env, JSStringRef text)
{
	return (*env)->NewString(env, (const jchar *)JSStringGetCharactersPtr(text), (jsize)JSStringGetLength(text));
}

static jobject boxed(JNIEnv *env, const char *className, const char *signature, jvalue value)
{
	jclass type = (*env)->FindClass(env, className);
	jmethodID valueOf = (NULL != type) ? (*env)->GetStaticMethodID(env, type, "valueOf", signature) : NULL;
	jobject result = NULL;

	if (NULL != valueOf) {
		result = (*env)->CallStaticObjectMethodA(env, type, valueOf, &value);
	}
	if (NULL != type) {
		(*env)->DeleteLocalRef(env, type);
	}
	return result;
}

/// Throws a QuickJsException carrying the text of a JavaScript exception value (or `fallback`).
static void throwScriptError(JNIEnv *env, JSContextRef context, JSValueRef exception, const char *fallback)
{
	JSStringRef text = (NULL != exception) ? JSValueToStringCopy(context, exception, NULL) : NULL;
	jclass failure;
	jmethodID constructor;
	jstring message;

	if ((*env)->ExceptionCheck(env)) {
		if (NULL != text) {
			JSStringRelease(text);
		}
		return;
	}
	failure = (*env)->FindClass(env, "app/cash/quickjs/QuickJsException");
	constructor = (NULL != failure) ? (*env)->GetMethodID(env, failure, "<init>", "(Ljava/lang/String;)V") : NULL;
	message = (NULL != text) ? javaStringFromJS(env, text) : (*env)->NewStringUTF(env, fallback);
	if (NULL != text) {
		JSStringRelease(text);
	}
	if ((NULL != constructor) && !(*env)->ExceptionCheck(env)) {
		jobject error = (*env)->NewObject(env, failure, constructor, message);

		if (NULL != error) {
			(*env)->Throw(env, (jthrowable)error);
		}
	}
}

static jobject toJava(JNIEnv *env, JSContextRef context, JSValueRef value, int depth)
{
	jvalue argument;

	if (NULL == value) {
		return NULL;
	}
	switch (JSValueGetType(context, value)) {
	case kJSTypeBoolean:
		argument.z = JSValueToBoolean(context, value) ? JNI_TRUE : JNI_FALSE;
		return boxed(env, "java/lang/Boolean", "(Z)Ljava/lang/Boolean;", argument);
	case kJSTypeNumber: {
		double number = JSValueToNumber(context, value, NULL);

		if ((number >= INT32_MIN) && (number <= INT32_MAX) && (number == floor(number)) &&
		    !((0.0 == number) && signbit(number))) {
			argument.i = (jint)number;
			return boxed(env, "java/lang/Integer", "(I)Ljava/lang/Integer;", argument);
		}
		argument.d = number;
		return boxed(env, "java/lang/Double", "(D)Ljava/lang/Double;", argument);
	}
	case kJSTypeString: {
		JSValueRef exception = NULL;
		JSStringRef text = JSValueToStringCopy(context, value, &exception);
		jstring result = NULL;

		if (NULL == text) {
			throwScriptError(env, context, exception, "could not read a string result");
			return NULL;
		}
		result = javaStringFromJS(env, text);
		JSStringRelease(text);
		return result;
	}
	case kJSTypeObject:
		if (JSValueIsArray(context, value) && (depth < MAX_ARRAY_DEPTH)) {
			/* Reading an element or the length can run script (getters, proxies) and throw. */
			JSValueRef exception = NULL;
			JSObjectRef array = JSValueToObject(context, value, &exception);
			JSStringRef lengthName = JSStringCreateWithUTF8CString("length");
			JSValueRef lengthValue = (NULL != array) ? JSObjectGetProperty(context, array, lengthName, &exception) : NULL;
			double length = ((NULL != lengthValue) && (NULL == exception)) ? JSValueToNumber(context, lengthValue, &exception) : -1;
			jclass objectClass;
			jobjectArray result = NULL;
			unsigned i;

			JSStringRelease(lengthName);
			if ((NULL == array) || (NULL == lengthValue) || (NULL != exception) || !(length >= 0) || (length > INT32_MAX)) {
				throwScriptError(env, context, exception, "could not read an array result");
				return NULL;
			}
			objectClass = (*env)->FindClass(env, "java/lang/Object");
			if (NULL != objectClass) {
				result = (*env)->NewObjectArray(env, (jsize)length, objectClass, NULL);
				(*env)->DeleteLocalRef(env, objectClass);
			}
			for (i = 0; (NULL != result) && (i < (unsigned)length); i++) {
				JSValueRef element = JSObjectGetPropertyAtIndex(context, array, i, &exception);
				jobject item;

				if ((NULL == element) || (NULL != exception)) {
					throwScriptError(env, context, exception, "could not read an array element");
					(*env)->DeleteLocalRef(env, result);
					return NULL;
				}
				item = toJava(env, context, element, depth + 1);
				if ((*env)->ExceptionCheck(env)) {
					(*env)->DeleteLocalRef(env, result);
					return NULL;
				}
				(*env)->SetObjectArrayElement(env, result, (jsize)i, item);
				if (NULL != item) {
					(*env)->DeleteLocalRef(env, item);
				}
			}
			return result;
		}
		return NULL;
	default: /* undefined, null, symbol, bigint */
		return NULL;
	}
}

/// Natives.jsCreate() -> a context handle (never 0).
static jlong jsCreate(JNIEnv *env, jclass unused)
{
	JSGlobalContextRef context = JSGlobalContextCreate(NULL);

	(void)unused;
	if (NULL == context) {
		throwJava(env, "app/cash/quickjs/QuickJsException", "could not create a JavaScript context");
		return 0;
	}
	return (jlong)(intptr_t)context;
}

/// Natives.jsEvaluate(long context, String script, String fileName) -> the result (see the top).
static jobject jsEvaluate(JNIEnv *env, jclass unused, jlong handle, jstring script, jstring fileName)
{
	JSGlobalContextRef context = (JSGlobalContextRef)(intptr_t)handle;
	JSStringRef source;
	JSStringRef url = NULL;
	JSValueRef exception = NULL;
	JSValueRef value;
	jobject result;

	(void)unused;
	if ((NULL == context) || (NULL == script)) {
		throwJava(env, "java/lang/NullPointerException", (NULL == context) ? "closed" : "script");
		return NULL;
	}
	source = jsStringFromJava(env, script);
	if (NULL == source) {
		return NULL;
	}
	if (NULL != fileName) {
		url = jsStringFromJava(env, fileName);
	}
	value = JSEvaluateScript(context, source, NULL, url, 1, &exception);
	JSStringRelease(source);
	if (NULL != url) {
		JSStringRelease(url);
	}
	if (NULL != exception) {
		throwScriptError(env, context, exception, "the script failed");
		return NULL;
	}
	if (NULL == value) {
		return NULL;
	}
	JSValueProtect(context, value);
	result = toJava(env, context, value, 0);
	JSValueUnprotect(context, value);
	return result;
}

/// Natives.jsClose(long context)
static void jsClose(JNIEnv *env, jclass unused, jlong handle)
{
	(void)env;
	(void)unused;
	if (0 != handle) {
		JSGlobalContextRelease((JSGlobalContextRef)(intptr_t)handle);
	}
}

int shukan_javascript_register(JNIEnv *env, jclass natives)
{
	static const JNINativeMethod methods[] = {
		{ "jsCreate", "()J", (void *)jsCreate },
		{ "jsEvaluate", "(JLjava/lang/String;Ljava/lang/String;)Ljava/lang/Object;", (void *)jsEvaluate },
		{ "jsClose", "(J)V", (void *)jsClose },
	};

	return (0 == (*env)->RegisterNatives(env, natives, methods, sizeof(methods) / sizeof(methods[0]))) ? 0 : -1;
}
