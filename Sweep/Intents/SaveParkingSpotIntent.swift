import AppIntents
import CoreLocation

/// The Shortcuts action behind the "when CarPlay disconnects" automation.
///
/// The bundled shortcut runs "Get Current Location" and passes it in: Shortcuts has its
/// own location permission, so this works while Sweep NYC is closed.
struct SaveParkingSpotIntent: AppIntent {
    static var title: LocalizedStringResource = "Save Parking Spot"
    static var description = IntentDescription(
        "Saves where you parked and sets street cleaning reminders for that block. Where there is no street cleaning, such as outside New York City, it clears the saved spot instead.")
    static var openAppWhenRun = false

    @Parameter(title: "Location", description: "Where the car is parked. Leave empty to use your current location.")
    var location: CLPlacemark?

    static var parameterSummary: some ParameterSummary {
        Summary("Save parking spot at \(\.$location)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let coordinate: CLLocationCoordinate2D
        if let passed = location?.location?.coordinate {
            coordinate = passed
        } else {
            do {
                coordinate = try await LocationProvider.shared.current().coordinate
            } catch {
                await Notifier.post(
                    id: "check-side", title: "Couldn't save your parking spot",
                    body: "Sweep NYC couldn't get your location. Open it to drop a pin on your car.")
                throw error
            }
        }

        let store = AppStore.shared
        let spot = try await store.park(at: coordinate)

        // No street cleaning block right by the car (out of town, a garage, a street without
        // signs): there is nothing to remind about, and the old spot is no longer true.
        guard let side = spot.option else {
            await store.clearSpot()
            await Notifier.post(
                id: "check-side", title: "Parking spot cleared",
                body: "No street cleaning where you parked. If that's wrong, open Sweep NYC and drop a pin on your car.")
            return .result(dialog: "No street cleaning where you parked, so your saved spot was cleared.")
        }

        // Always say what was saved: GPS can land mid-road or on the wrong side, and one tap fixes it.
        await Notifier.post(
            id: "check-side",
            title: "Parked on \(side.street), \(side.sideText.lowercased())",
            body: "Street cleaning is \(side.rule.text). Wrong spot or side? Open Sweep NYC to change it.")
        return .result(dialog: "Parked on \(side.street), \(side.sideText.lowercased()). Street cleaning is \(side.rule.text).")
    }
}

struct ClearParkingSpotIntent: AppIntent {
    static var title: LocalizedStringResource = "Clear Parking Spot"
    static var description = IntentDescription("Forgets the saved spot and cancels its reminders.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppStore.shared.clearSpot()
        return .result()
    }
}

struct SweepShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SaveParkingSpotIntent(),
            phrases: ["Save my parking spot in \(.applicationName)", "I parked with \(.applicationName)"],
            shortTitle: "Save Parking Spot",
            systemImageName: "parkingsign.circle.fill")
        AppShortcut(
            intent: ClearParkingSpotIntent(),
            phrases: ["Clear my parking spot in \(.applicationName)"],
            shortTitle: "Clear Parking Spot",
            systemImageName: "car.side.arrowtriangle.up")
    }
}
