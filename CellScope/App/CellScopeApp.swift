import SwiftData
import SwiftUI
import UserNotifications

@main
struct CellScopeApp: App {
    @State private var launch = Launch()

    var body: some Scene {
        WindowGroup {
            Group {
                switch launch.result {
                case .success(let model):
                    RootView()
                        .environment(model)
                        .environment(model.cellular)
                        .environment(model.location)
                        .environment(model.logger)
                        .environment(model.signal)
                        .environment(model.lab)
                        .modelContainer(model.container)
                case .failure(let error):
                    ContentUnavailableView("Local storage could not be opened", systemImage: "externaldrive.badge.exclamationmark",
                                           description: Text("\(error.localizedDescription)\n\nFree some space and reopen CellScope. Nothing has been deleted."))
                }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
        }
    }
}

@MainActor
@Observable
private final class Launch {
    let result: Result<AppModel, Error>
    init() { result = Result { try AppModel() } }
}

/// Owns the services for the lifetime of the app.
@MainActor
@Observable
final class AppModel {
    /// For the Shortcuts action, which iOS runs outside the view hierarchy.
    private(set) static var shared: AppModel?

    let container: ModelContainer
    let cellular = CellularMonitor()
    let location = LocationMonitor()
    let signal = SignalHistory()
    let lab = PositioningLabModel()
    let logger: ObservationLogger
    let testPhone: TestPhone
    private let presenter = NotificationPresenter()

    init() throws {
        container = try Store.makeContainer()
        logger = ObservationLogger(context: container.mainContext, cellular: cellular, location: location)
        testPhone = TestPhone(container: container)
        cellular.start()
        signal.start()
        UNUserNotificationCenter.current().delegate = presenter
        Self.shared = self
    }
}

/// Without this, iOS hides notifications that arrive while the app is open.
private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}

/// Launch arguments used by the CI smoke test, such as `-startTab map`. Always nil in release builds.
enum DebugLaunch {
    static func value(_ key: String) -> String? {
        #if DEBUG
        return UserDefaults.standard.string(forKey: key)
        #else
        return nil
        #endif
    }
}

enum AppTab: String { case overview, cellular, map, observations, research }

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var tab = DebugLaunch.value("startTab").flatMap(AppTab.init(rawValue:)) ?? .overview

    var body: some View {
        TabView(selection: $tab) {
            OverviewView().tabItem { Label("Overview", systemImage: "gauge.with.dots.needle.33percent") }.tag(AppTab.overview)
            CellularView().tabItem { Label("Cellular", systemImage: "antenna.radiowaves.left.and.right") }.tag(AppTab.cellular)
            MapView().tabItem { Label("Map", systemImage: "map") }.tag(AppTab.map)
            ObservationsView().tabItem { Label("Observations", systemImage: "list.bullet.rectangle") }.tag(AppTab.observations)
            ResearchView().tabItem { Label("Research", systemImage: "scope") }.tag(AppTab.research)
        }
        .onChange(of: phase, initial: true) { _, new in
            updateGPS()
            if new == .active { model.cellular.refresh() }
        }
        .onChange(of: tab) { updateGPS() }
        .onAppear { if DebugLaunch.value("autoRecord") != nil { model.logger.start() } }
    }

    /// GPS runs for display only on the two tabs that show it.
    private func updateGPS() {
        model.location.isDisplayed = phase == .active && (tab == .overview || tab == .map)
    }
}
