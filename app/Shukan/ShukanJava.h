//
//  ShukanJava.h
//  Shukan
//
//  Starts the Java VM that is linked into the app and runs Java code in it. Java is only
//  a sandbox for Mihon extensions; the rest of the app is Swift.
//

#ifndef ShukanJava_h
#define ShukanJava_h

#include <stddef.h>

/// Starts the VM, once per process, on its own thread with a large stack, and leaves it running.
///
/// - javaHome: the runtime image folder inside the app bundle (the `jre` folder).
/// - classPath: the Java class path, such as the path of a jar in the bundle.
/// - tmpDir, homeDir: writable folders in the app's sandbox.
/// - report: receives a few lines about the VM that started, or a message if it did not.
///
/// Blocks until the VM is up or has failed, so call it off the main thread.
/// Returns 0 on success.
int shukan_java_start(const char *javaHome, const char *classPath,
                      const char *tmpDir, const char *homeDir,
                      char *report, size_t reportSize);

/// Asks the VM about to be started to send the host's HTTP exchanges through URLSession
/// (`-Dshukan.httpTransport=urlsession`) instead of Java's sockets. Experimental and off by default;
/// only the Debug launch argument `--http-transport urlsession` turns it on (DebugLaunch.swift).
/// Has an effect only before `shukan_java_start`.
void shukan_java_use_urlsession(int enabled);

/// Runs the Java self-test (`SelfTest.run`, from runtime/tests) on the VM's thread and
/// copies its report, one line per check, into `report`.
/// Returns 0 if the test ran and every check passed, 1 if a check failed, -1 if it could not run.
int shukan_java_selftest(const char *tmpDir, char *report, size_t reportSize);

/// Calls the static Java method `className.methodName(String) -> String` (className in JNI form,
/// such as `shukan/host/real/RealRunnerKt`) on the VM's thread and copies its answer, or a message
/// saying why it could not run, into `output`. Used by the Debug sweep mode (DebugLaunch.swift).
/// Blocks until the method returns. Returns 0 if it returned a string, -1 otherwise.
int shukan_java_run_static(const char *className, const char *methodName, const char *argument,
                           char *output, size_t outputSize);

/// Receives the answer to `shukan_java_call_async`, on a thread of the VM's: hand it on and return.
///
/// - status: 0 if the host answered, -1 if the call could not be made (the VM is not running, for example).
/// - response: a NUL-terminated UTF-8 string to release with `shukan_java_free`; set on failure too (a
///   response document describing the problem), NULL only when memory ran out.
typedef void (*ShukanJavaAnswer)(void *context, int status, char *response);

/// Sends one request document of the bridge contract (docs/bridge-contract.md) to the Kotlin host
/// (`shukan.host.Bridge`). Returns at once and calls `answered` exactly once with the response document
/// (before it returns, if the VM is not running).
///
/// - request: the request as a NUL-terminated UTF-8 JSON string; it is copied.
/// - control: nonzero for `host.cancel`; it is served by a worker of its own, so it never waits
///   behind slow calls.
///
/// Many calls may be in flight at once; none of them holds a thread of the app.
void shukan_java_call_async(const char *request, int control, ShukanJavaAnswer answered, void *context);

/// `shukan_java_call_async`, waiting for the answer. Returns its status and sets `response`.
int shukan_java_call(const char *request, int control, char **response);

/// Collects the VM's garbage and gives the free memory back to the system. Blocks for some
/// milliseconds, so call it off the main thread. Does nothing while the VM is not running.
void shukan_java_release_memory(void);

/// Releases a response of `shukan_java_call` or `shukan_java_call_async`.
void shukan_java_free(char *text);

#endif /* ShukanJava_h */
