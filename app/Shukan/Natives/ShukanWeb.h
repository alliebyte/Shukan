//
//  ShukanWeb.h
//  Shukan
//
//  The app's side of the channel to the host's web view stand-ins (ShukanWeb.c). Swift sees this
//  through the bridging header; it needs no JNI types.
//

#ifndef ShukanWeb_h
#define ShukanWeb_h

#include <stddef.h>

/// Receives one message (UTF-8 JSON, not NUL-terminated) the host sends to the app's web views. Called
/// on a Java thread; it must copy the bytes and return at once.
typedef void (*shukan_web_handler)(const char *json, size_t length);

/// Installs the app's web view handler (NULL removes it). Until one is installed the host sees no web
/// views and reports Cloudflare checks as errors.
void shukan_web_install(shukan_web_handler handler);

/// Queues one message (UTF-8 JSON) for the host; any thread. The bytes are copied.
void shukan_web_post(const char *json, size_t length);

#endif /* ShukanWeb_h */
