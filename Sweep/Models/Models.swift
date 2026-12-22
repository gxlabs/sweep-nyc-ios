import CoreLocation
import Foundation

/// Everything in the app is computed in New York time, wherever the phone is.
enum NYC {
    static let timeZone = TimeZone(identifier: "America/New_York")!

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c
    }()

    static let defaultCenter = CLLocationCoordinate2D(latitude: 40.7831, longitude: -73.9712)

    /// Whether a coordinate is in or right next to the five boroughs: a box around the city limits.
    static func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        (40.48...40.93).contains(coordinate.latitude) && (-74.27...(-73.68)).contains(coordinate.longitude)
    }

    /// "2027-01-18" — the key used for suspension lookups.
    static func dayKey(_ date: Date) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    static func timeText(_ date: Date) -> String { formatter("h:mm a").string(from: date) }
    static func weekdayText(_ date: Date) -> String { formatter("EEEE").string(from: date) }
    static func dayText(_ date: Date) -> String { formatter("EEE, MMM d").string(from: date) }
}

/// A street cleaning window parsed from a sign: which weekdays and what hours.
struct CleaningRule: Codable, Hashable {
    /// Calendar weekdays, 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int>
    /// Minutes after midnight.
    var startMinute: Int
    var endMinute: Int

    /// Length of the window, allowing for one that runs past midnight.
    var durationMinutes: Int {
        let d = (endMinute - startMinute + 1440) % 1440
        return d == 0 ? 1440 : d
    }

    var daysText: String {
        let names = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let sorted = weekdays.sorted()
        if sorted == [2, 3, 4, 5, 6, 7] { return "Mon–Sat" }
        if sorted == [2, 3, 4, 5, 6] { return "Mon–Fri" }
        if sorted == [1, 2, 3, 4, 5, 6, 7] { return "Every day" }
        let parts = sorted.map { names[$0] }
        return parts.count == 2 ? parts.joined(separator: " & ") : parts.joined(separator: ", ")
    }

    var timeText: String {
        let (s, sm) = Self.clock(startMinute)
        let (e, em) = Self.clock(endMinute)
        if sm == em, !sm.isEmpty { return "\(s)–\(e) \(em)" }
        return "\(s)\(sm.isEmpty ? "" : " " + sm)–\(e)\(em.isEmpty ? "" : " " + em)"
    }

    var text: String { "\(daysText) \(timeText)" }

    private static func clock(_ minute: Int) -> (String, String) {
        let m = ((minute % 1440) + 1440) % 1440
        if m == 0 { return ("Midnight", "") }
        if m == 720 { return ("Noon", "") }
        let h24 = m / 60, mm = m % 60
        let h = h24 % 12 == 0 ? 12 : h24 % 12
        return (mm == 0 ? "\(h)" : String(format: "%d:%02d", h, mm), h24 < 12 ? "AM" : "PM")
    }
}

/// One side of one street near the car, with the cleaning rule posted there.
struct CurbOption: Codable, Hashable, Identifiable {
    var street: String
    /// N, S, E or W as published by NYC DOT.
    var side: String
    var fromStreet: String?
    var toStreet: String?
    var rule: CleaningRule
    /// Distance from the car to the nearest matching sign.
    var distanceFeet: Double
    /// Distance from the car to this side's curb line (the line through its signs).
    var curbDistanceFeet: Double?
    var signLatitude: Double
    var signLongitude: Double

    var id: String { "\(street)|\(side)|\(rule.text)" }

    var sideText: String {
        switch side.uppercased() {
        case "N": "North side"
        case "S": "South side"
        case "E": "East side"
        case "W": "West side"
        default: "Side \(side)"
        }
    }

    /// "North", "South", "East" or "West".
    var shortSide: String { sideText.replacingOccurrences(of: " side", with: "") }

    var betweenText: String? {
        guard let a = fromStreet, let b = toStreet, !a.isEmpty, !b.isEmpty else { return nil }
        return "between \(a) and \(b)"
    }

    var signCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: signLatitude, longitude: signLongitude)
    }
}

struct ParkedSpot: Codable, Equatable {
    var latitude: Double
    var longitude: Double
    var savedAt: Date
    /// Sides of the street found near the car.
    var candidates: [CurbOption] = []
    /// The side the driver confirmed.
    var option: CurbOption?
    /// True once the driver has either picked a side or said there is no cleaning here.
    var confirmed = false

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct ReminderSettings: Codable, Equatable {
    var eveningBefore = true
    /// Hour of the evening-before reminder, 0–23.
    var eveningHour = 20
    var leadEnabled = true
    var leadMinutes = 60
    var notifySuspensions = true
}

struct Plate: Codable, Hashable, Identifiable {
    var number: String
    var state: String
    var id: String { "\(state)-\(number)" }
}

struct Ticket: Codable, Hashable, Identifiable {
    var summons: String
    var plate: String
    var state: String
    var issueDate: Date?
    var issueDateText: String
    var violation: String
    var fine: Double
    var amountDue: Double
    var county: String?
    var status: String?
    var imageURL: URL?
    var id: String { summons }
}

/// A boot or tow case for unpaid judgments, from the Department of Finance.
struct TowCase: Codable, Hashable, Identifiable {
    var caseNumber: String
    var plate: String
    var state: String
    var status: String
    var bootDate: String?
    var towed: Bool
    var amountOwed: Double
    var id: String { caseNumber }

    var isOpen: Bool { !status.lowercased().contains("redeem") && !status.lowercased().contains("closed") }
}
