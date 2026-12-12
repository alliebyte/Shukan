//
//  DebugLaunch.swift
//  Shukan
//
//  Launch arguments for checking the app from the command line, mostly in the Simulator, where
//  the app runs the same Java runtime as on a device (built for the Simulator by runtime/). Debug
//  builds only; a Release build ignores them.
//
//      xcrun simctl launch <device> com.shukanreader.app --open diagnostics
//      xcrun simctl launch <device> com.shukanreader.app --open extensions
//      xcrun simctl launch <device> com.shukanreader.app --open diagnostics --extension /path/to/ext.jar
//      xcrun simctl launch --console-pty <device> com.shukanreader.app \
//          --sweep /path/to/arguments.txt --classpath <host test class path>
//      xcrun simctl launch --console-pty <device> com.shukanreader.app --open extensions \
//          --install <packageName>         (or --update, --remove, --mark-outdated)
//      xcrun simctl launch <device> com.shukanreader.app --http-transport urlsession
//
//  `--open` shows that screen over the tab bar at launch. `--extension` gives the bridge diagnostics
//  an extension jar to walk through instead of an installed one (its signer is then not compared
//  with an install record). A Simulator app can read the Mac's files, so the path can point
//  anywhere on the Mac.
//
//  `--install`, `--update`, `--remove` and `--mark-outdated` do what the Extensions screen's
//  buttons do, for one package, once the saved repositories and installed list are loaded and the
//  indexes refreshed, and print the outcome (`[extensions] install <package>: ok` or the message).
//
//  `--http-transport urlsession` starts the VM with the experimental URLSession transport for the
//  host's OkHttp client (host/README.md, "The network transport"); without it, or with `java`, the
//  client uses Java's sockets and TLS, the default. It combines with any other argument, and the VM
//  report on the diagnostics screen says which transport is in use (`http transport:`).
//
//  `--sweep` runs the compatibility sweep (tools/sweep.sh with SWEEP_IN=simulator) instead of
//  waiting for a tap: it starts the VM with `--classpath` at the front of its class path, calls
//  `shukan.host.real.RealRunnerKt.runFromFile` with the arguments file (one argument per line:
//  output file, delay in ms, optional --read-pages, then the extension jars), prints the summary and exits. With
//  `--runner <class>` it calls that class's `runFromFile(String) -> String` instead, such as
//  `shukan/host/shims/ShimTestsKt` (the host's tests of images, text and JavaScript; the arguments
//  file is then not read).
//

import Foundation
import ShukanExtensions
import SwiftUI

nonisolated enum DebugLaunch {
    /// The screen named by `--open`.
    static var screen: DebugScreen? { value(after: "--open").flatMap(DebugScreen.init(rawValue:)) }

    /// The extension jar named by `--extension`, for the bridge diagnostics.
    static var diagnosticsExtension: URL? { value(after: "--extension").map { URL(fileURLWithPath: $0) } }

    /// Entries to put first on the VM's class path, from `--classpath`.
    static var extraClassPath: String? { value(after: "--classpath") }

    /// The HTTP transport named by `--http-transport` (`urlsession` or `java`); nil means Java.
    static var httpTransport: String? { value(after: "--http-transport") }

    /// The sweep's arguments file, from `--sweep`.
    static var sweepArguments: String? { value(after: "--sweep") }

    /// The class whose `runFromFile` `--sweep` calls, from `--runner`.
    static var sweepRunner: String { value(after: "--runner") ?? "shukan/host/real/RealRunnerKt" }

    /// An install, update, removal or mark-outdated of one package, from the matching flag.
    static var extensionAction: (action: String, package: String)? {
        for flag in ["--install", "--update", "--remove", "--mark-outdated"] {
            if let package = value(after: flag) { return (String(flag.dropFirst(2)), package) }
        }
        return nil
    }

    private static func value(after flag: String) -> String? {
        #if DEBUG
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
        #else
        return nil
        #endif
    }

    #if DEBUG
    /// Runs the sweep named by `--sweep` and ends the process; blocks, so call it off the main thread.
    static func runSweep(arguments: String) -> Never {
        let start = JavaRuntime.start()
        print(start.report, terminator: "")
        guard start.status == 0 else {
            print("sweep: the Java VM did not start")
            exit(1)
        }
        var output = [CChar](repeating: 0, count: 4096)
        let status = shukan_java_run_static(sweepRunner, "runFromFile", arguments,
                                            &output, output.count)
        print("sweep: \(String(cString: output))")
        fflush(stdout)
        exit(status == 0 ? 0 : 1)
    }
    #endif
}

enum DebugScreen: String, Identifiable {
    case diagnostics
    case extensions

    var id: String { rawValue }
}

extension View {
    /// Shows the screen named by `--open`, or runs the sweep named by `--sweep` (Debug builds).
    func debugLaunch() -> some View {
        modifier(DebugLaunchModifier())
    }
}

private struct DebugLaunchModifier: ViewModifier {
    @Environment(ExtensionsModel.self) private var extensions
    @State private var screen = DebugLaunch.screen

    func body(content: Content) -> some View {
        #if DEBUG
        content
            .sheet(item: $screen) { screen in
                NavigationStack {
                    switch screen {
                    case .diagnostics: BridgeDiagnosticsView()
                    case .extensions: ExtensionsView()
                    }
                }
            }
            .task {
                if let arguments = DebugLaunch.sweepArguments {
                    Thread.detachNewThread { DebugLaunch.runSweep(arguments: arguments) }
                }
                if let (action, package) = DebugLaunch.extensionAction {
                    await runExtensionAction(action, package)
                }
            }
        #else
        content
        #endif
    }

    #if DEBUG
    private func runExtensionAction(_ action: String, _ package: String) async {
        await extensions.start()
        let installed = extensions.installedItems.first { $0.installed.packageName == package }
        switch action {
        case "install":
            let entry = extensions.catalogInputs.lazy
                .compactMap { input in input.index.extensions.first { $0.packageName == package }.map { CatalogEntry(repo: input.repo, item: $0) } }
                .first
            guard let entry else { return print("[extensions] install \(package): not in any repository's list") }
            await extensions.install(entry)
        case "update":
            guard let installed else { return print("[extensions] update \(package): not installed") }
            await extensions.update(installed)
        case "remove":
            guard let installed else { return print("[extensions] remove \(package): not installed") }
            await extensions.remove(installed.installed)
        default:
            guard let installed else { return print("[extensions] mark-outdated \(package): not installed") }
            await extensions.markOutdated(installed.installed)
        }
        if let failure = extensions.failure {
            print("[extensions] \(action) \(package): \(ExtensionMessages.title(failure))\n\(ExtensionMessages.text(failure.error))")
        } else {
            let now = extensions.installedItems.first { $0.installed.packageName == package }
            print("[extensions] \(action) \(package): ok, now \(now.map { "\($0.installed.versionName) (\($0.installed.versionCode)), \($0.status)" } ?? "not installed")")
        }
    }
    #endif
}
