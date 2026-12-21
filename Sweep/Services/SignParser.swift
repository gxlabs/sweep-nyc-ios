import Foundation

/// Turns NYC DOT sign text such as
/// "NO PARKING (SANITATION BROOM SYMBOL) MONDAY THURSDAY 9AM-10:30AM <->"
/// into a `CleaningRule`.
enum SignParser {
    private static let dayPrefixes = ["SUN": 1, "MON": 2, "TUE": 3, "WED": 4, "THU": 5, "FRI": 6, "SAT": 7]
    private static let dayPattern = #"\b(SUN|MON|TUE|WED|THU|FRI|SAT)[A-Z]*\b"#
    private static let timeToken = #"(MIDNIGHT|NOON|\d{1,2}(?::\d{2})?\s*(?:[AP]M)?)"#

    static func isStreetCleaning(_ description: String) -> Bool {
        description.uppercased().contains("BROOM")
    }

    static func parse(_ description: String) -> CleaningRule? {
        var text = description.uppercased()
        // Drop parentheticals: "(SANITATION BROOM SYMBOL)", "(SUPERSEDES SP-413C)".
        text = text.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
        // Repair split meridiems: "10A M" → "10AM".
        text = text.replacingOccurrences(of: #"(\d)\s*([AP])\s*\.?\s*M\b"#, with: "$1$2M", options: .regularExpression)

        guard let (start, end) = times(in: text) else { return nil }
        let days = weekdays(in: text)
        guard !days.isEmpty else { return nil }
        return CleaningRule(weekdays: days, startMinute: start, endMinute: end)
    }

    // MARK: Times

    private static func times(in text: String) -> (Int, Int)? {
        let pattern = timeToken + #"\s*(?:-|–|TO|THRU)\s*"# + timeToken
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r1 = Range(m.range(at: 1), in: text),
              let r2 = Range(m.range(at: 2), in: text)
        else { return nil }
        let rawStart = String(text[r1]), rawEnd = String(text[r2])
        guard let end = minutes(rawEnd, fallbackMeridiem: nil) else { return nil }
        // "8-9:30AM": the start borrows the end's meridiem.
        let endMeridiem = rawEnd.contains("PM") ? "PM" : (rawEnd.contains("AM") ? "AM" : nil)
        guard var start = minutes(rawStart, fallbackMeridiem: endMeridiem) else { return nil }
        // "11-1PM" borrowed PM wrongly: 11 PM start with a 1 PM end means 11 AM.
        if !rawStart.contains("M"), start > end, start >= 720 { start -= 720 }
        return (start, end)
    }

    private static func minutes(_ token: String, fallbackMeridiem: String?) -> Int? {
        let t = token.trimmingCharacters(in: .whitespaces)
        if t == "MIDNIGHT" { return 0 }
        if t == "NOON" { return 720 }
        let meridiem = t.hasSuffix("PM") ? "PM" : (t.hasSuffix("AM") ? "AM" : fallbackMeridiem)
        let digits = t.replacingOccurrences(of: #"\s*[AP]M$"#, with: "", options: .regularExpression)
        let parts = digits.split(separator: ":")
        guard let h = Int(parts[0]), (1...12).contains(h) else { return nil }
        let m = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        guard let meridiem, m < 60 else { return nil }
        return (h % 12 + (meridiem == "PM" ? 12 : 0)) * 60 + m
    }

    // MARK: Days

    private static func weekdays(in text: String) -> Set<Int> {
        let found = matches(dayPattern, in: text)

        // "EXCEPT SUNDAY" — every day but the ones named after EXCEPT.
        if let exceptRange = text.range(of: "EXCEPT") {
            let excluded = Set(matches(dayPattern, in: String(text[exceptRange.upperBound...])).map(\.day))
            let before = matches(dayPattern, in: String(text[..<exceptRange.lowerBound]))
            if before.isEmpty { return Set(1...7).subtracting(excluded) }
            return Set(before.map(\.day)).subtracting(excluded)
        }

        // "MONDAY-FRIDAY" / "MONDAY THRU FRIDAY" — an inclusive range.
        let rangePattern = #"\b(SUN|MON|TUE|WED|THU|FRI|SAT)[A-Z]*\s*(?:-|–|THRU|THROUGH|TO)\s*(SUN|MON|TUE|WED|THU|FRI|SAT)[A-Z]*\b"#
        if let regex = try? NSRegularExpression(pattern: rangePattern),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let a = Range(m.range(at: 1), in: text), let b = Range(m.range(at: 2), in: text),
           let from = dayPrefixes[String(text[a])], let to = dayPrefixes[String(text[b])] {
            var days = Set<Int>()
            var d = from
            while true {
                days.insert(d)
                if d == to { break }
                d = d % 7 + 1
            }
            return days
        }

        return Set(found.map(\.day))
    }

    private static func matches(_ pattern: String, in text: String) -> [(day: Int, range: NSRange)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let r = Range(m.range(at: 1), in: text), let day = dayPrefixes[String(text[r])] else { return nil }
            return (day, m.range)
        }
    }
}
