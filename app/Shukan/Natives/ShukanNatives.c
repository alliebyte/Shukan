//
//  ShukanNatives.c
//  Shukan
//
//  Registers the native methods of shukan.host.natives.Natives (see ShukanNatives.h).
//

#include "ShukanNatives.h"

#include <TargetConditionals.h>

int shukan_natives_register(JNIEnv *env)
{
	jclass natives = (*env)->FindClass(env, "shukan/host/natives/Natives");
	int status = -1;

	if (NULL == natives) {
		(*env)->ExceptionClear(env);
		return -1;
	}
	if ((0 == shukan_images_register(env, natives)) && (0 == shukan_text_register(env, natives)) &&
	    (0 == shukan_javascript_register(env, natives)) && (0 == shukan_http_register(env, natives)) &&
	    (0 == shukan_brotli_register(env, natives)) && (0 == shukan_web_register(env, natives))) {
		status = 0;
	}
	(*env)->ExceptionClear(env);
	(*env)->DeleteLocalRef(env, natives);
	return status;
}

#if TARGET_OS_OSX
/* The Mac dylib (System.load from Natives' static initialiser). In the app the VM's starter calls
 * shukan_natives_register instead, and a JNI_OnLoad there would clash with the runtime's names. */
JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved)
{
	JNIEnv *env = NULL;

	(void)reserved;
	if (JNI_OK != (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_8)) {
		return JNI_ERR;
	}
	return (0 == shukan_natives_register(env)) ? JNI_VERSION_1_8 : JNI_ERR;
}
#endif
