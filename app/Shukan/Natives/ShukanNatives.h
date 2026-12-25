//
//  ShukanNatives.h
//  Shukan
//
//  The native half of the Android stand-ins that need the operating system: image decoding and
//  encoding (ImageIO and CoreGraphics) and text (CoreText) for android.graphics and android.text,
//  and a JavaScript engine
//  (JavaScriptCore) for app.cash.quickjs.QuickJs, the URLSession transport of the host's OkHttp
//  client (ShukanHTTP.m, shukan.host.network), Brotli (ShukanBrotli.c), and the channel to the app's web views (ShukanWeb.c,
//  shukan.host.web). The Java half is shukan.host.natives.Natives in
//  ../host. The same C files are built into the app (iOS) and into a dylib for the Mac tests
//  (host/build.gradle.kts, task nativeLibrary), so the Mac tests run this code too.
//

#ifndef ShukanNatives_h
#define ShukanNatives_h

#include <jni.h>
#include "ShukanWeb.h"

/// Registers the native methods of shukan.host.natives.Natives with the VM. In the app it is called
/// once on the VM's thread after the VM has started; on the Mac, JNI_OnLoad calls it when the dylib
/// is loaded. Returns 0 on success, -1 if the class is not on the class path or registration failed
/// (no Java exception is left pending).
int shukan_natives_register(JNIEnv *env);

/* Internal: the parts in ShukanImages.c, ShukanText.c, ShukanJavaScript.c, ShukanHTTP.m, ShukanBrotli.c and ShukanWeb.c. */
int shukan_images_register(JNIEnv *env, jclass natives);
int shukan_javascript_register(JNIEnv *env, jclass natives);
int shukan_text_register(JNIEnv *env, jclass natives);
int shukan_http_register(JNIEnv *env, jclass natives);
int shukan_brotli_register(JNIEnv *env, jclass natives);
int shukan_web_register(JNIEnv *env, jclass natives);

#endif /* ShukanNatives_h */
