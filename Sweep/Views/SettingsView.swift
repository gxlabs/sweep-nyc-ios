import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationsOn = true

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                if !notificationsOn {
                    Section {
                        Label("Notifications are off, so reminders can't reach you.", systemImage: "bell.slash.fill")
                            .foregroundStyle(.red)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }

                Section {
                    if let status = store.todayStatus {
                        Label(status.message.isEmpty ? (status.suspended ? "Suspended today." : "In effect today.") : status.message,
                              systemImage: status.suspended ? "checkmark.seal.fill" : "calendar")
                            .foregroundStyle(status.suspended ? .green : .primary)
                    } else {
                        Text("Today's status isn't available right now.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(SuspensionCalendar.subscribableYears, id: \.self) { year in
                        Link(destination: SuspensionCalendar.subscribeURL(year: year)) {
                            Label("Add \(String(year)) calendar", systemImage: "calendar.badge.plus")
                        }
                    }
                } header: {
                    Text("Alternate side parking")
                } footer: {
                    Text("Adds the city's suspension days to your Calendar app.")
                }

                Section {
                    Toggle("Evening before", isOn: $store.settings.eveningBefore)
                    if store.settings.eveningBefore {
                        Picker("Time", selection: $store.settings.eveningHour) {
                            ForEach(16..<24, id: \.self) { hour in
                                Text("\(hour - 12) PM").tag(hour)
                            }
                        }
                        Toggle("Tell me when it's suspended", isOn: $store.settings.notifySuspensions)
                    }
                    Toggle("Before cleaning starts", isOn: $store.settings.leadEnabled)
                    if store.settings.leadEnabled {
                        Picker("How long before", selection: $store.settings.leadMinutes) {
                            ForEach([15, 30, 45, 60, 90, 120], id: \.self) { minutes in
                                Text(Schedule.leadText(minutes)).tag(minutes)
                            }
                        }
                    }
                } header: {
                    Text("Reminders")
                } footer: {
                    Text("Reminders skip days when alternate side parking is suspended.")
                }

                Section {
                    NavigationLink {
                        ShortcutGuideView()
                    } label: {
                        Label("Save my spot automatically", systemImage: "car.fill")
                    }
                } footer: {
                    Text("Use a Shortcuts automation to save your spot when CarPlay or your car's Bluetooth disconnects.")
                }

                Section {
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label("About", systemImage: "info.circle")
                    }
                }
            }
            .navigationTitle("Settings")
            .task { await checkNotifications() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await checkNotifications() }
                }
            }
        }
    }

    /// Only warn once the driver has actually turned notifications down.
    private func checkNotifications() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsOn = status != .denied
    }
}

struct ShortcutGuideView: View {
    private let steps: [(String, String)] = [
        ("Open Shortcuts", "Go to the Automation tab and tap +."),
        ("Pick the trigger", "Choose CarPlay, then Disconnects, then Run Immediately. No CarPlay? Choose Bluetooth and your car instead."),
        ("Pick the shortcut", "Tap Next and choose Sweep NYC: Update Spot from My Shortcuts."),
    ]
    /// The shared "Sweep NYC: Update Spot" shortcut. Opens in Shortcuts on its Add Shortcut screen.
    private let shortcutLink = URL(string: "https://www.icloud.com/shortcuts/0e0aa6b714604a62aa56ab2fbb3ac128")!

    var body: some View {
        List {
            Section {
                Button {
                    UIApplication.shared.open(shortcutLink)
                } label: {
                    Label("Add the shortcut", systemImage: "plus.app")
                        .font(.headline)
                }
            } header: {
                Text("First")
            } footer: {
                Text("Opens Shortcuts. Tap Add Shortcut to get Sweep NYC: Update Spot.")
            }

            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.headline)
                            .frame(width: 28, height: 28)
                            .background(Color.accentColor.opacity(0.15), in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.0).font(.headline)
                            Text(step.1).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Button {
                    if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                } label: {
                    Label("Open Shortcuts", systemImage: "arrow.up.forward.app")
                }
            } header: {
                Text("Then run it when you park")
            } footer: {
                Text("iOS only lets you create the CarPlay trigger yourself. After that, Sweep NYC saves your spot and sets reminders every time you park.")
            }
        }
        .navigationTitle("Automatic parking")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Who made the app, why it is free, where its data comes from, and a way to say thanks.
private struct AboutView: View {
    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image("AppLogo")
                        .resizable()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    Text("Sweep NYC").font(.headline)
                    Text("Version \(version)")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Link("Built by gxlabs LLC", destination: URL(string: "https://www.gxlabs.co")!)
                        Text("·").foregroundStyle(.secondary)
                        Link("Support", destination: URL(string: "https://www.gxlabs.co/sweep-nyc/support")!)
                    }
                    .font(.caption)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section {
                Text("Sweep NYC is free, and always will be. It runs on public data the city publishes for free, so it doesn't charge for it.")
                Text("There is no account, no ads and no tracking. Your parking spot and license plates stay on your iPhone.")
            } header: {
                Text("Free and private")
            }
            .font(.footnote)

            Section {
                Text("Sign locations come from NYC DOT and can be out of date. The sign on the street always wins.")
                Text("Ticket risk counts tickets the city recorded on each block from \(RiskLayer.periodText). It shows where enforcement is heavy, not your odds of a ticket.")
                Text("Sweep NYC is not affiliated with the City of New York. Data from NYC Open Data.")
            } header: {
                Text("About the data")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            Section {
                Link("Privacy policy", destination: URL(string: "https://www.gxlabs.co/sweep-nyc/privacy-policy")!)
                Link("Terms and conditions", destination: URL(string: "https://www.gxlabs.co/sweep-nyc/terms-and-conditions")!)
                Link("Source code", destination: URL(string: "https://github.com/gxlabs/sweep-nyc-ios")!)
            }

            Section {
                Link(destination: URL(string: "https://buymeacoffee.com/gxlabs")!) {
                    Label("Buy me a coffee", systemImage: "cup.and.saucer.fill")
                }
            } footer: {
                Text("Sweep NYC stays free either way. If it saved you a ticket and you'd like to say thanks, a donation is welcome.")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
