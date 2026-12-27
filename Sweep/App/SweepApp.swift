import BackgroundTasks
import SwiftUI
import UserNotifications

@main
struct SweepApp: App {
    static let refreshTask = "co.gxlabs.sweep-nyc.refresh"

    @Environment(\.scenePhase) private var scenePhase
    @State private var store = AppStore.shared
    private let notificationDelegate = NotificationDelegate()

    init() {
        UNUserNotificationCenter.current().delegate = notificationDelegate
        Notifier.registerCategories()
        // Load the ticket-risk lines off the main thread so the map has them ready.
        Task.detached(priority: .userInitiated) { _ = RiskLayer.shared }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .task { await store.refreshSuspensions() }
                .task { await DataFiles.checkForUpdate() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await store.refreshSuspensions() }
            case .background:
                scheduleRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            await AppStore.shared.backgroundRefresh()
            await MainActor.run { SweepApp.scheduleRefresh() }
        }
    }

    private func scheduleRefresh() { Self.scheduleRefresh() }

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Parking", systemImage: "parkingsign.circle.fill") { ParkingView() }
            Tab("Tickets", systemImage: "doc.text.magnifyingglass") { TicketsView() }
            Tab("Settings", systemImage: "gearshape.fill") { SettingsView() }
        }
    }
}
