import SwiftUI
import Testing
@testable import Sweep

/// Renders the sign to PNG files for a visual check. Run with TEST_RUNNER_SIGN_DIR=<folder>.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SIGN_DIR"] != nil))
struct SignSnapshotTests {
    @MainActor @Test func renderSigns() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIGN_DIR"]!)
        let rules: [(String, CleaningRule)] = [
            ("one-day", CleaningRule(weekdays: [3], startMinute: 480, endMinute: 660)),
            ("two-days", CleaningRule(weekdays: [3, 6], startMinute: 540, endMinute: 630)),
            ("except-sunday", CleaningRule(weekdays: [2, 3, 4, 5, 6, 7], startMinute: 450, endMinute: 480)),
            ("long-hours", CleaningRule(weekdays: [2, 5], startMinute: 690, endMinute: 780)),
            ("three-days", CleaningRule(weekdays: [2, 3, 5], startMinute: 540, endMinute: 630)),
        ]
        for (name, rule) in rules {
            let renderer = ImageRenderer(content: ParkingSignView(rule: rule, width: 396).padding(12).background(Color(white: 0.8)))
            renderer.scale = 2
            let data = try #require(renderer.uiImage?.pngData())
            try data.write(to: folder.appendingPathComponent("\(name).png"))
        }
    }
}
