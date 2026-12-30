import ActivityKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: NotificationSettings
    @Environment(\.dismiss) private var dismiss
    @State private var systemLiveActivitiesEnabled: Bool

    private let systemLiveActivitiesStatus: () -> Bool
    private let observeSystemLiveActivities: Bool
    private let leadTimeOptions = [10, 15, 20, 30, 60]

    init(
        settings: NotificationSettings,
        systemLiveActivitiesStatus: (() -> Bool)? = nil,
        observeSystemLiveActivities: Bool = true
    ) {
        self.settings = settings
        let status = systemLiveActivitiesStatus ?? { ActivityAuthorizationInfo().areActivitiesEnabled }
        self.systemLiveActivitiesStatus = status
        self.observeSystemLiveActivities = observeSystemLiveActivities
        _systemLiveActivitiesEnabled = State(initialValue: status())
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("Lead Time", selection: $settings.leadTime) {
                        ForEach(leadTimeOptions, id: \.self) { minutes in
                            Text("\(minutes) min").tag(minutes)
                        }
                    }

                    Toggle("Rain Starting", isOn: $settings.rainStartEnabled)
                    Toggle("Rain Ending", isOn: $settings.rainEndEnabled)
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Lead time is how far in advance you'll be notified before rain starts or stops.")
                }

                Section {
                    if systemLiveActivitiesEnabled {
                        Toggle("Live Activities", isOn: $settings.liveActivitiesEnabled)
                    } else {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            HStack {
                                Text("Live Activities")
                                    .foregroundColor(.primary)
                                Spacer()
                                Text("Off in iOS")
                                    .foregroundColor(.secondary)
                                Image(systemName: "arrow.up.forward.app")
                                    .foregroundColor(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                } header: {
                    Text("Live Activities")
                } footer: {
                    if systemLiveActivitiesEnabled {
                        Text("Show rain countdowns on the Lock Screen and Dynamic Island. Turning this off hides both; regular rain notifications stay on.")
                    } else {
                        Text("Live Activities are turned off in iOS Settings. Turn them on there to show rain countdowns on the Lock Screen and Dynamic Island. Regular rain notifications still work.")
                    }
                }

                Section("Temperature") {
                    Toggle("Use Celsius", isOn: $settings.useCelsius)
                }

                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Text("Location & Permissions")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "arrow.up.forward.app")
                                .foregroundColor(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                } header: {
                    Text("Location Settings")
                } footer: {
                    Text("Change location settings to \"Always Allow\" to get precipitation alerts everywhere, even if you never open the app.")
                }

                Section("Quiet Hours") {
                    Toggle("Enable Quiet Hours", isOn: $settings.quietHoursEnabled)

                    if settings.quietHoursEnabled {
                        DatePicker("Start", selection: $settings.quietHoursStart, displayedComponents: .hourAndMinute)
                        DatePicker("End", selection: $settings.quietHoursEnd, displayedComponents: .hourAndMinute)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                systemLiveActivitiesEnabled = systemLiveActivitiesStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                systemLiveActivitiesEnabled = systemLiveActivitiesStatus()
            }
            .task {
                guard observeSystemLiveActivities else { return }
                for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates {
                    systemLiveActivitiesEnabled = enabled
                }
            }
        }
    }
}
