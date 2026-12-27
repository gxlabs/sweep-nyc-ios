import CoreLocation
import Foundation
import Observation

/// App state, saved to disk on every change. Shared by the screens and the Shortcuts action.
@MainActor
@Observable
final class AppStore {
    static let shared = AppStore()

    private struct Saved: Codable {
        var spot: ParkedSpot?
        var settings = ReminderSettings()
        var plates: [Plate] = []
        var tickets: [Ticket] = []
        var towCases: [TowCase] = []
        var seenSummons: Set<String> = []
        var seenTowCases: Set<String> = []
        var baselinedPlates: Set<String> = []
        var emergencySuspensions: SuspensionCalendar.Days = [:]
        var ticketsCheckedAt: Date?
    }

    private static let key = "sweep.state.v1"
    private let defaults: UserDefaults
    private var saved: Saved { didSet { persist() } }

    /// Planned + emergency suspensions, by day key.
    private(set) var suspensions: SuspensionCalendar.Days = [:]
    /// Today's 311 status line, when known.
    private(set) var todayStatus: SuspensionCalendar.LiveStatus?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let decoded = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = decoded
        } else {
            saved = Saved()
        }
        reloadSuspensions()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }

    // MARK: Read access

    var spot: ParkedSpot? { saved.spot }
    var plates: [Plate] { saved.plates }
    var tickets: [Ticket] { saved.tickets }
    var towCases: [TowCase] { saved.towCases }
    var ticketsCheckedAt: Date? { saved.ticketsCheckedAt }

    var settings: ReminderSettings {
        get { saved.settings }
        set {
            saved.settings = newValue
            Task { await rescheduleReminders() }
        }
    }

    /// Ticket history for the block side the car is on.
    var spotRisk: BlockRisk? {
        saved.spot?.option.flatMap(RiskLayer.shared.risk(for:))
    }

    var nextCleaning: CleaningOccurrence? {
        guard let rule = saved.spot?.option?.rule else { return nil }
        return Schedule.nextActive(for: rule, after: .now, suspensions: suspensions)
    }

    /// The next posted window if it is suspended (so the card can say "you can stay").
    var nextSuspended: CleaningOccurrence? {
        guard let rule = saved.spot?.option?.rule,
              let first = Schedule.occurrences(for: rule, after: .now, suspensions: suspensions, count: 1).first,
              first.isSuspended else { return nil }
        return first
    }

    // MARK: Parking

    /// Saves the car's position and looks up the cleaning rules around it.
    /// The side of the street is whichever curb line the position is nearest to.
    @discardableResult
    func park(at coordinate: CLLocationCoordinate2D) async throws -> ParkedSpot {
        let candidates = try await SignService.nearby(coordinate)
        let spot = ParkedSpot(
            latitude: coordinate.latitude, longitude: coordinate.longitude, savedAt: .now,
            candidates: candidates, option: candidates.first, confirmed: true)
        saved.spot = spot
        await rescheduleReminders()
        return spot
    }

    /// Confirms which side the car is on; `nil` means no street cleaning applies.
    func chooseSide(_ option: CurbOption?) async {
        guard var spot = saved.spot else { return }
        spot.option = option
        spot.confirmed = true
        saved.spot = spot
        await rescheduleReminders()
    }

    /// The side to flip to: the other side of the same street if there is one, else the next nearest.
    var otherSide: CurbOption? {
        guard let spot = saved.spot, let current = spot.option else { return nil }
        let others = spot.candidates.filter { $0 != current }
        return others.first { $0.street == current.street && $0.side != current.side } ?? others.first
    }

    func switchSide() async {
        if let other = otherSide { await chooseSide(other) }
    }

    /// The Switch Side button on the saved-spot notification.
    func switchSideFromNotification() async {
        await switchSide()
        guard let side = saved.spot?.option else { return }
        await Notifier.postParked(side, canSwitch: otherSide != nil)
    }

    func clearSpot() async {
        saved.spot = nil
        await rescheduleReminders()
    }

    // MARK: Suspensions and reminders

    private var relevantYears: [Int] {
        let year = NYC.calendar.component(.year, from: .now)
        return [year, year + 1]
    }

    private func reloadSuspensions() {
        var days = SuspensionCalendar.planned(years: relevantYears)
        let todayKey = NYC.dayKey(.now)
        for (key, reason) in saved.emergencySuspensions where key >= todayKey { days[key] = reason }
        suspensions = days
    }

    /// Pulls the latest calendar and today's/tomorrow's live status, then reschedules.
    func refreshSuspensions() async {
        await SuspensionCalendar.refreshPlanned(years: relevantYears)
        var emergency = saved.emergencySuspensions.filter { $0.key >= NYC.dayKey(.now) }
        for offset in 0...1 {
            guard let day = NYC.calendar.date(byAdding: .day, value: offset, to: .now),
                  let status = await SuspensionCalendar.liveStatus(for: day) else { continue }
            if offset == 0 { todayStatus = status }
            let key = NYC.dayKey(day)
            if status.suspended {
                emergency[key] = Self.shortReason(status.message)
            } else {
                emergency[key] = nil
            }
        }
        if emergency != saved.emergencySuspensions { saved.emergencySuspensions = emergency }
        reloadSuspensions()
        await rescheduleReminders()
    }

    /// "Alternate side parking and meters are suspended for Christmas Day." → "Christmas Day".
    nonisolated static func shortReason(_ message: String) -> String {
        let reason = SuspensionCalendar.reason(from: message)
        return reason == "Holiday" && !message.isEmpty ? "a city suspension" : reason
    }

    func rescheduleReminders() async {
        guard let option = saved.spot?.option else {
            await Notifier.replaceReminders(with: [])
            return
        }
        let planned = Schedule.reminders(for: option, settings: saved.settings, suspensions: suspensions, now: .now)
        await Notifier.replaceReminders(with: planned)
    }

    // MARK: Plates and tickets

    func addPlate(number: String, state: String) {
        let plate = Plate(number: TicketService.normalize(number), state: state.uppercased())
        guard !plate.number.isEmpty, !saved.plates.contains(plate) else { return }
        saved.plates.append(plate)
    }

    func removePlate(_ plate: Plate) {
        saved.plates.removeAll { $0 == plate }
        saved.tickets.removeAll { $0.plate == plate.number && $0.state == plate.state }
        saved.towCases.removeAll { $0.plate == plate.number && $0.state == plate.state }
        saved.baselinedPlates.remove(plate.id)
    }

    /// Fetches tickets and boot/tow cases for every plate. Returns an error message if any lookup failed.
    @discardableResult
    func refreshTickets(notify: Bool) async -> String? {
        var failure: String?
        var allTickets: [Ticket] = []
        var allTows: [TowCase] = []
        var seenSummons = saved.seenSummons
        var seenTows = saved.seenTowCases
        var baselined = saved.baselinedPlates

        for plate in saved.plates {
            do {
                let tickets = try await TicketService.tickets(for: plate)
                let tows = (try? await TicketService.towCases(for: plate)) ?? saved.towCases.filter { $0.plate == plate.number }
                allTickets += tickets
                allTows += tows

                // The first lookup for a plate is the baseline: old tickets are not news.
                if baselined.contains(plate.id), notify {
                    for ticket in tickets where !seenSummons.contains(ticket.summons) {
                        await Notifier.post(
                            id: "ticket-\(ticket.summons)",
                            title: "New ticket for \(plate.number)",
                            body: "\(ticket.violation), issued \(ticket.issueDateText). \(Self.money(ticket.amountDue)) due.")
                    }
                    for tow in tows where !seenTows.contains(tow.caseNumber) && tow.isOpen {
                        await Notifier.post(
                            id: "tow-\(tow.caseNumber)",
                            title: tow.towed ? "\(plate.number) was towed" : "\(plate.number) was booted",
                            body: "The city opened a case for unpaid tickets. \(Self.money(tow.amountOwed)) owed.")
                    }
                }
                seenSummons.formUnion(tickets.map(\.summons))
                seenTows.formUnion(tows.map(\.caseNumber))
                baselined.insert(plate.id)
            } catch {
                failure = error.localizedDescription
                allTickets += saved.tickets.filter { $0.plate == plate.number && $0.state == plate.state }
                allTows += saved.towCases.filter { $0.plate == plate.number && $0.state == plate.state }
            }
        }

        var next = saved
        next.tickets = allTickets
        next.towCases = allTows
        next.seenSummons = seenSummons
        next.seenTowCases = seenTows
        next.baselinedPlates = baselined
        if failure == nil { next.ticketsCheckedAt = .now }
        saved = next
        return failure
    }

    static func money(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(amount == amount.rounded() ? 0 : 2)))
    }

    /// Work done when iOS wakes the app in the background.
    func backgroundRefresh() async {
        await refreshSuspensions()
        if !saved.plates.isEmpty { await refreshTickets(notify: true) }
    }
}
