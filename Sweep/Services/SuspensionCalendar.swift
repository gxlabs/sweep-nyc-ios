import Foundation

/// Days when alternate side parking is suspended.
///
/// Planned suspensions come from NYC DOT's yearly calendar file (bundled, and
/// refreshed from nyc.gov). Last-minute ones (snow, emergencies) come from the
/// NYC 311 daily status.
enum SuspensionCalendar {
    /// Day key ("2027-01-18") → reason ("Martin Luther King, Jr. Day").
    typealias Days = [String: String]

    // MARK: Planned calendar

    /// Years worth subscribing to: this year, and next year too once it is close.
    static var subscribableYears: [Int] {
        let now = NYC.calendar.dateComponents([.year, .month], from: .now)
        return now.month! >= 11 ? [now.year!, now.year! + 1] : [now.year!]
    }

    /// The same file as a calendar subscription link, which opens the Calendar app.
    static func subscribeURL(year: Int) -> URL {
        URL(string: "webcal://www.nyc.gov/html/dot/downloads/misc/\(year)-alternate-side.ics")!
    }

    static func calendarURL(year: Int) -> URL {
        URL(string: "https://www.nyc.gov/html/dot/downloads/misc/\(year)-alternate-side.ics")!
    }

    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    private static func cacheFile(year: Int) -> URL {
        cacheDirectory.appendingPathComponent("asp-\(year).ics")
    }

    /// Planned suspensions from the downloaded copy if there is one, else the bundled copy.
    static func planned(years: [Int]) -> Days {
        var days: Days = [:]
        for year in years {
            let cached = try? String(contentsOf: cacheFile(year: year), encoding: .utf8)
            let bundled = Bundle.main.url(forResource: "asp-\(year)", withExtension: "ics")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            if let text = cached ?? bundled {
                days.merge(parse(ics: text)) { a, _ in a }
            }
        }
        return days
    }

    /// Downloads this year's and next year's calendar when the saved copy is over a week old.
    static func refreshPlanned(years: [Int]) async {
        for year in years {
            let file = cacheFile(year: year)
            if let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) < 7 * 86_400 { continue }
            guard let data = try? await HTTP.data(from: calendarURL(year: year)),
                  let text = String(data: data, encoding: .utf8), !parse(ics: text).isEmpty else { continue }
            try? data.write(to: file, options: .atomic)
        }
    }

    static func parse(ics: String) -> Days {
        // Unfold continuation lines (they start with a space or tab).
        var lines: [String] = []
        for raw in ics.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            if let first = raw.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(String(raw))
            }
        }

        var days: Days = [:]
        var start: String?, end: String?, summary = "", description = ""
        for line in lines {
            if line == "BEGIN:VEVENT" {
                start = nil; end = nil; summary = ""; description = ""
            } else if line.hasPrefix("DTSTART") {
                start = dateValue(line)
            } else if line.hasPrefix("DTEND") {
                end = dateValue(line)
            } else if line.hasPrefix("SUMMARY") {
                summary = value(line)
            } else if line.hasPrefix("DESCRIPTION") {
                description = value(line)
            } else if line == "END:VEVENT" {
                guard summary.localizedCaseInsensitiveContains("suspended"), let start,
                      let first = date(compact: start) else { continue }
                // DTEND is exclusive; a missing one means a single day.
                let last = end.flatMap(date(compact:)) ?? NYC.calendar.date(byAdding: .day, value: 1, to: first)!
                var day = first
                var guardCount = 0
                while day < last, guardCount < 14 {
                    days[NYC.dayKey(day)] = reason(from: description)
                    day = NYC.calendar.date(byAdding: .day, value: 1, to: day)!
                    guardCount += 1
                }
            }
        }
        return days
    }

    private static func value(_ line: String) -> String {
        guard let colon = line.firstIndex(of: ":") else { return "" }
        return String(line[line.index(after: colon)...])
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\n", with: " ")
    }

    private static func dateValue(_ line: String) -> String? {
        let v = value(line)
        return v.count >= 8 ? String(v.prefix(8)) : nil
    }

    private static func date(compact: String) -> Date? {
        guard compact.count == 8, let y = Int(compact.prefix(4)),
              let m = Int(compact.dropFirst(4).prefix(2)), let d = Int(compact.suffix(2)) else { return nil }
        return NYC.calendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    /// "Alternate Side Parking suspended for Christmas Day. Parking meters…" → "Christmas Day".
    static func reason(from description: String) -> String {
        guard let range = description.range(of: #"suspended for (.+?)\.(\s|$)"#, options: [.regularExpression, .caseInsensitive]) else {
            return "Holiday"
        }
        return String(description[range])
            .replacingOccurrences(of: #"^suspended for "#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
    }

    // MARK: Live status

    struct LiveStatus: Equatable {
        var suspended: Bool
        var message: String
    }

    /// The 311 "today in NYC" status for alternate side parking on a given day.
    static func liveStatus(for date: Date) async -> LiveStatus? {
        let day = NYC.formatter("MM/dd/yyyy").string(from: date)
        guard let url = URL(string: "https://portal.311.nyc.gov/home-cal/?today=\(day)"),
              let data = try? await HTTP.data(from: url) else { return nil }
        return parseLive(data)
    }

    static func parseLive(_ data: Data) -> LiveStatus? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              let asp = results.first(where: { ($0["CalendarName"] as? String) == "Alternate Side Parking" })
        else { return nil }
        let status = (asp["CalendarDetailStatus"] as? String ?? "").uppercased()
        let message = asp["CalendarDetailMessage"] as? String ?? ""
        return LiveStatus(suspended: status == "SUSPENDED", message: message)
    }
}
