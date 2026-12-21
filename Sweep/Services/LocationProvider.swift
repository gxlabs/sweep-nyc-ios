import CoreLocation
import Foundation

/// One-shot location fixes.
@MainActor
final class LocationProvider: NSObject {
    static let shared = LocationProvider()

    enum LocationError: LocalizedError {
        case denied
        case unavailable

        var errorDescription: String? {
            switch self {
            case .denied: "Location access is off for Sweep NYC. Turn it on in Settings, or move the map to your car."
            case .unavailable: "Couldn't get your location. Move the map to your car instead."
            }
        }
    }

    private let manager = CLLocationManager()

    override private init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    var isDenied: Bool {
        manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
    }

    func requestAuthorization() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// The first usable fix, or an error after ten seconds.
    func current() async throws -> CLLocation {
        if isDenied { throw LocationError.denied }
        if manager.authorizationStatus == .notDetermined { throw LocationError.unavailable }
        if let last = manager.location, last.timestamp.timeIntervalSinceNow > -10, last.horizontalAccuracy < 50 {
            return last
        }
        let found = try? await withThrowingTaskGroup(of: CLLocation?.self) { group in
            group.addTask {
                for try await update in CLLocationUpdate.liveUpdates() {
                    if let location = update.location, location.horizontalAccuracy >= 0 { return location }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let found else { throw LocationError.unavailable }
        return found
    }
}
