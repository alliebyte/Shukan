//
//  JavaRuntime.swift
//  Shukan
//
//  Starting the Java VM that is linked into the app, and the Java self-test. Both block, so call
//  them off the main thread.
//

import Foundation

nonisolated enum JavaRuntime {
    static var resources: String { Bundle.main.resourcePath ?? "" }

    /// Starts the VM with the host's jars and the self-test jar on its class path.
    static func start() -> (status: Int32, report: String) {
        let hostFolder = resources + "/host"
        let hostJars = ((try? FileManager.default.contentsOfDirectory(atPath: hostFolder)) ?? [])
            .filter { $0.hasSuffix(".jar") }
            .sorted()
            .map { hostFolder + "/" + $0 }
        // A `--classpath` from a Debug launch goes first, so the host classes it names win over the
        // bundled jars (the Simulator sweep runs the host as just built).
        let extra = DebugLaunch.extraClassPath.map { [$0] } ?? []
        let classPath = (extra + hostJars + [resources + "/selftest.jar"]).joined(separator: ":")

        // URLSession is an experimental transport, only on with a Debug launch argument.
        shukan_java_use_urlsession(DebugLaunch.httpTransport == "urlsession" ? 1 : 0)
        var buffer = [CChar](repeating: 0, count: 4096)
        let status = shukan_java_start(resources + "/jre", classPath,
                                       NSTemporaryDirectory(), NSHomeDirectory(),
                                       &buffer, buffer.count)
        return (status, String(cString: buffer))
    }

    /// Runs the Java self-test (runtime/tests/SelfTest.java) and returns its report.
    static func runSelfTest() -> String {
        var buffer = [CChar](repeating: 0, count: 16384)
        _ = shukan_java_selftest(NSTemporaryDirectory() + "selftest", &buffer, buffer.count)
        return String(cString: buffer)
    }
}
