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

        // Out of town the automation still fires on every drive. The old spot is no longer true,
        // but there is nothing worth a notification.
        guard NYC.contains(coordinate) else {
            await store.clearSpot()
            return .result(dialog: "You're outside New York City, so your saved spot was cleared.")
        }

        let spot = try await store.park(at: coordinate)

        // No street cleaning block right by the car (a garage, a street without
        // signs): there is nothing to remind about, and the old spot is no longer true.
        guard let side = spot.option else {
            await store.clearSpot()
            return .result(dialog: "No street cleaning where you parked, so your saved spot was cleared.")
        }

        // Always say what was saved: GPS can land mid-road or on the wrong side, and the
        // notification's Switch Side button fixes it without opening the app.
        await Notifier.postParked(side, canSwitch: store.otherSide != nil)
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
