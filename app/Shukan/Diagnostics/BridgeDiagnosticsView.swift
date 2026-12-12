//
//  BridgeDiagnosticsView.swift
//  Shukan
//
//  Settings › Developer › Bridge diagnostics: runs the whole bridge chain on the device and lists
//  each step as it finishes (see BridgeDiagnostics.swift). With extensions installed, a menu picks
//  the one to walk through; changing it runs the steps again. Its text is not translated, since the
//  screen goes before the App Store release.
//

import ShukanExtensions
import SwiftUI
import UIKit

struct BridgeDiagnosticsView: View {
    @Environment(ExtensionsModel.self) private var model
    @State private var steps: [DiagnosticStep] = []
    @State private var finished = false
    @State private var loaded = false
    /// The package name of the extension to walk through; nil picks the first installed one.
    @State private var chosen: String?

    private var selected: InstalledExtension? {
        model.installed.first { $0.packageName == chosen } ?? model.installed.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: "The bridge, end to end on this device")
                    .foregroundStyle(.secondary)

                if model.installed.count > 1 {
                    Picker(selection: $chosen) {
                        ForEach(model.installed) { installed in
                            Text(verbatim: "\(installed.name) \(installed.versionName)").tag(Optional(installed.packageName))
                        }
                    } label: {
                        Text(verbatim: "Extension")
                    }
                    .pickerStyle(.menu)
                } else if let selected {
                    Text(verbatim: "Extension: \(selected.name) \(selected.versionName)")
                        .font(.subheadline)
                }

                ForEach(steps) { step in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(step.ok ? .green : .red)
                            Text(step.title).font(.headline)
                            Spacer()
                            Text(verbatim: "\(step.milliseconds) ms")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(step.detail)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        if let path = step.imagePath, let image = UIImage(contentsOfFile: path) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(10)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }

                if !finished {
                    HStack {
                        ProgressView()
                        Text(verbatim: "Working…")
                    }
                } else {
                    Text(verbatim: steps.allSatisfy(\.ok) ? "All steps passed." : "A step failed; see above.")
                        .font(.headline)
                }

                Text(verbatim: "\(hardwareIdentifier), iOS \(UIDevice.current.systemVersion)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Bridge diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: chosen) {
            if !loaded {
                await model.loadSaved()
                loaded = true
                if chosen == nil, let first = model.installed.first?.packageName {
                    chosen = first   // runs this task again, with the choice made
                    return
                }
            }
            steps = []
            finished = false
            // A Debug build launched with `--extension <jar>` walks that jar instead (DebugLaunch.swift).
            let override = DebugLaunch.diagnosticsExtension.map {
                DiagnosticExtension(name: $0.lastPathComponent, jar: $0, signingKey: nil)
            }
            let installed = override ?? selected.map {
                DiagnosticExtension(name: $0.name, jar: model.jar(of: $0), signingKey: $0.signingKey,
                                    convertedJarSHA256: $0.convertedFromAPK == true ? $0.sha256 : nil)
            }
            for await step in BridgeDiagnostics.run(installed: installed) {
                steps.append(step)
            }
            finished = !Task.isCancelled
        }
    }

    private var hardwareIdentifier: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

#Preview {
    NavigationStack { BridgeDiagnosticsView() }
        .environment(ExtensionsModel.live())
}
