import Foundation

/// One street cleaning window on a specific date.
struct CleaningOccurrence: Equatable {
    var start: Date
    var end: Date
    /// Set when alternate side parking is suspended that day.
    var suspendedReason: String?

    var isSuspended: Bool { suspendedReason != nil }
}

struct PlannedReminder: Equatable {
    var id: String
    var fireDate: Date
    var title: String
    var body: String
}

enum Schedule {
    /// Upcoming cleaning windows for a rule, including suspended ones (flagged).
    static func occurrences(
        for rule: CleaningRule, after now: Date, suspensions: SuspensionCalendar.Days, count: Int = 4
    ) -> [CleaningOccurrence] {
        var result: [CleaningOccurrence] = []
        let today = NYC.calendar.startOfDay(for: now)
        // Start one day back so a window that began before midnight is still seen.
        for offset in -1..<60 where result.count < count {
            guard let day = NYC.calendar.date(byAdding: .day, value: offset, to: today),
                  rule.weekdays.contains(NYC.calendar.component(.weekday, from: day)),
                  let start = NYC.calendar.date(
                      bySettingHour: rule.startMinute / 60, minute: rule.startMinute % 60, second: 0, of: day)
            else { continue }
            let end = start.addingTimeInterval(Double(rule.durationMinutes) * 60)
            guard end > now else { continue }
            result.append(CleaningOccurrence(start: start, end: end, suspendedReason: suspensions[NYC.dayKey(day)]))
        }
        return result
    }

    /// The next window the driver actually has to move for.
    static func nextActive(
        for rule: CleaningRule, after now: Date, suspensions: SuspensionCalendar.Days
    ) -> CleaningOccurrence? {
        occurrences(for: rule, after: now, suspensions: suspensions, count: 12).first { !$0.isSuspended }
    }

    /// The notifications to schedule for a parked car.
    static func reminders(
        for option: CurbOption, settings: ReminderSettings, suspensions: SuspensionCalendar.Days, now: Date
    ) -> [PlannedReminder] {
        var planned: [PlannedReminder] = []
        let place = "\(option.street) (\(option.sideText.lowercased()))"
        let upcoming = occurrences(for: option.rule, after: now, suspensions: suspensions, count: 4)

        for occurrence in upcoming {
            let key = NYC.dayKey(occurrence.start)
            let startText = NYC.timeText(occurrence.start)
            let evening = eveningBefore(occurrence.start, hour: settings.eveningHour)

            if let reason = occurrence.suspendedReason {
                if settings.notifySuspensions, settings.eveningBefore, evening > now {
                    planned.append(PlannedReminder(
                        id: "asp-suspended-\(key)", fireDate: evening,
                        title: "No street cleaning tomorrow",
                        body: "Alternate side parking is suspended for \(reason). Your car can stay on \(place)."))
                }
                continue
            }

            if settings.eveningBefore, evening > now {
                planned.append(PlannedReminder(
                    id: "asp-evening-\(key)", fireDate: evening,
                    title: "Move your car by \(startText) tomorrow",
                    body: "Street cleaning on \(place), \(option.rule.timeText)."))
            }

            if settings.leadEnabled {
                let lead = occurrence.start.addingTimeInterval(-Double(settings.leadMinutes) * 60)
                if lead > now {
                    planned.append(PlannedReminder(
                        id: "asp-lead-\(key)", fireDate: lead,
                        title: "Street cleaning in \(leadText(settings.leadMinutes))",
                        body: "Move your car from \(place) before \(startText)."))
                } else if occurrence.start > now {
                    // Parked inside the warning window: say so right away.
                    planned.append(PlannedReminder(
                        id: "asp-lead-\(key)", fireDate: now.addingTimeInterval(5),
                        title: "Street cleaning starts at \(startText)",
                        body: "You parked on \(place), where cleaning runs \(option.rule.timeText) today."))
                }
            }
        }
        return planned
    }

    static func eveningBefore(_ start: Date, hour: Int) -> Date {
        let day = NYC.calendar.startOfDay(for: start)
        let previous = NYC.calendar.date(byAdding: .day, value: -1, to: day)!
        return NYC.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: previous)!
    }

    static func leadText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        if minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return "\(minutes / 60) hr \(minutes % 60) min"
    }
}
