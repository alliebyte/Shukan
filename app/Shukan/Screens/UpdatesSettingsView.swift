// SPDX-License-Identifier: MPL-2.0

import SwiftUI
import UIKit
import UserNotifications

struct UpdatesSettingsView: View {
    @Environment(LibraryUpdateManager.self) private var updater
    @AppStorage(UpdateSettingsKeys.autoRefreshOnOpen) private var autoRefreshOnOpen = true
    @AppStorage(UpdateSettingsKeys.minimumAutoRefreshInterval) private var minimumAutoRefreshInterval: Double = 3600
    @AppStorage(UpdateSettingsKeys.backgroundRefreshEnabled) private var backgroundRefreshEnabled = true
    @AppStorage(UpdateSettingsKeys.notificationsEnabled) private var notificationsEnabled = false
    @AppStorage(UpdateSettingsKeys.useFetchInterval) private var useFetchInterval = true
    @AppStorage(UpdateSettingsKeys.skipCompleted) private var skipCompleted = true
    @AppStorage(UpdateSettingsKeys.skipWithUnread) private var skipWithUnread = false
    @AppStorage(UpdateSettingsKeys.skipNotStarted) private var skipNotStarted = false
    @State private var showingDeniedAlert = false

    private static let throttleOptions: [(label: LocalizedStringKey, seconds: Double)] = [
        ("15 minutes", 900),
        ("30 minutes", 1800),
        ("1 hour", 3600),
        ("3 hours", 10_800),
        ("6 hours", 21_600),
        ("12 hours", 43_200),
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Refresh on App Open", isOn: $autoRefreshOnOpen)
                if autoRefreshOnOpen {
                    Picker("Minimum Interval", selection: $minimumAutoRefreshInterval) {
                        ForEach(Self.throttleOptions, id: \.seconds) { option in
                            Text(option.label).tag(option.seconds)
                        }
                    }
                }
                Toggle("Background Refresh", isOn: $backgroundRefreshEnabled)
            } header: {
                Text("Automatic Checks")
            } footer: {
                Text("On-open checks wait for the minimum interval so rapid relaunches don't spam sources. Background refresh runs when iOS schedules it.")
            }

            Section {
                Toggle("New Chapter Notifications", isOn: Binding(
                    get: { notificationsEnabled },
                    set: { newValue in
                        if newValue {
                            Task {
                                let granted = await updater.requestNotificationPermission()
                                if granted {
                                    notificationsEnabled = true
                                } else {
                                    notificationsEnabled = false
                                    showingDeniedAlert = true
                                }
                            }
                        } else {
                            notificationsEnabled = false
                        }
                    }
                ))
                if updater.notificationStatus == .denied {
                    Button("Open Notification Settings", systemImage: "bell.slash") {
                        openSystemSettings()
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("Sends grouped notifications when new chapters are found. Hidden adult extensions are excluded unless shown in Extension settings.")
            }

            Section {
                Toggle(isOn: $useFetchInterval) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Expected Release Schedule")
                        Text("Estimates each series' cadence from recent chapter upload dates (1–30 days) and waits until it's due.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $skipCompleted) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Skip Completed Series")
                        Text("Skips series marked Completed or Publishing finished.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $skipWithUnread) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Skip Series with Unread Chapters")
                        Text("Waits until you catch up on existing chapters.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $skipNotStarted) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Skip Unstarted Series")
                        Text("Skips series where you haven't started reading any chapter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Smart Updates")
            } footer: {
                Text("Smart filters apply to automatic and library-wide updates. Opening or refreshing an individual series always checks it.")
            }
        }
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await updater.refreshNotificationStatus()
            if notificationsEnabled && updater.notificationStatus == .denied {
                notificationsEnabled = false
            }
        }
        .onChange(of: backgroundRefreshEnabled) {
            updater.scheduleBackgroundRefresh()
        }
        .onChange(of: useFetchInterval) {
            updater.scheduleBackgroundRefresh()
        }
        .onChange(of: skipCompleted) {
            updater.scheduleBackgroundRefresh()
        }
        .onChange(of: skipWithUnread) {
            updater.scheduleBackgroundRefresh()
        }
        .onChange(of: skipNotStarted) {
            updater.scheduleBackgroundRefresh()
        }
        .alert("Notifications are disabled", isPresented: $showingDeniedAlert) {
            Button("Open Settings") { openSystemSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow notifications for Shūkan in iOS Settings to get alerts for new chapters.")
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

#Preview {
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let updater = LibraryUpdateManager(library: library)
    NavigationStack {
        UpdatesSettingsView()
    }
    .environment(library)
    .environment(updater)
}
