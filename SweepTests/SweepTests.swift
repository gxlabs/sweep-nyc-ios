import CoreLocation
import Foundation
import Testing
@testable import Sweep

private func nyDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    NYC.calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

struct SignParserTests {
    @Test func twoDays() {
        let rule = SignParser.parse("NO PARKING (SANITATION BROOM SYMBOL) MONDAY THURSDAY 9AM-10:30AM <-> (SUPERSEDES SP-413C)")
        #expect(rule == CleaningRule(weekdays: [2, 5], startMinute: 540, endMinute: 630))
        #expect(rule?.text == "Mon & Thu 9–10:30 AM")
    }

    @Test func crossesNoon() {
        let rule = SignParser.parse("NO PARKING (SANITATION BROOM SYMBOL) TUESDAY FRIDAY 11:30AM-1PM <->")
        #expect(rule == CleaningRule(weekdays: [3, 6], startMinute: 690, endMinute: 780))
        #expect(rule?.text == "Tue & Fri 11:30 AM–1 PM")
    }

    @Test func exceptSunday() {
        let rule = SignParser.parse("NO PARKING (SANITATION BROOM SYMBOL) 7:30AM-8AM EXCEPT SUNDAY <->")
        #expect(rule == CleaningRule(weekdays: [2, 3, 4, 5, 6, 7], startMinute: 450, endMinute: 480))
    }

    @Test func nightSign() {
        let rule = SignParser.parse("NO PARKING (SANITATION BROOM SYMBOL) MOON & STARS (SYMBOLS) TUESDAY FRIDAY MIDNIGHT-3AM <-> (SUPERSEDES SP-841C)")
        #expect(rule == CleaningRule(weekdays: [3, 6], startMinute: 0, endMinute: 180))
    }

    @Test func dayRange() {
        let rule = SignParser.parse("NO PARKING (SANITATION BROOM SYMBOL) MONDAY-FRIDAY 7:30AM-8AM <-> (SUPERSEDES SP-857C)")
        #expect(rule?.weekdays == [2, 3, 4, 5, 6])
    }

    @Test func noonAndTypos() {
        #expect(SignParser.parse("NO PARKING (SANITATION BROOMM SYMBOL) FRIDAY 10:30AM-NOON -->")
            == CleaningRule(weekdays: [6], startMinute: 630, endMinute: 720))
        #expect(SignParser.parse("NO PARKING (SANITATION BROOM SYMBOL) TUESDAY FRIDAY 10A M-11:30AM -->")
            == CleaningRule(weekdays: [3, 6], startMinute: 600, endMinute: 690))
    }

    /// Every distinct street cleaning sign text in the city's dataset (snapshot).
    @Test func coversRealSigns() throws {
        struct Entry: Decodable { var sign_description: String; var n: String }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("broom.json")
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
        var total = 0, parsed = 0
        var misses: [String] = []
        for entry in entries {
            let count = Int(entry.n) ?? 0
            total += count
            if let rule = SignParser.parse(entry.sign_description), rule.durationMinutes <= 360 {
                parsed += count
            } else {
                misses.append("\(entry.n)  \(entry.sign_description)")
            }
        }
        let coverage = Double(parsed) / Double(total)
        print("SIGN COVERAGE \(parsed)/\(total) = \(coverage); \(misses.count) unparsed texts")
        for miss in misses.prefix(40) { print("MISS \(miss)") }
        #expect(coverage > 0.99)
    }
}

struct StatePlaneTests {
    // Reference pairs from NYC 311 records, which publish both systems.
    static let pairs: [(x: Double, y: Double, lat: Double, lon: Double)] = [
        (998388, 188531, 40.68413952135013, -73.94902410591199),
        (993901, 214426, 40.75522108129511, -73.96516527690265),
        (998716, 224670, 40.783331625296334, -73.94776376881805),
    ]

    @Test func forwardMatchesCityData() {
        for p in Self.pairs {
            let r = StatePlane.forward(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
            #expect(abs(r.x - p.x) < 3)
            #expect(abs(r.y - p.y) < 3)
        }
    }

    @Test func inverseMatchesCityData() {
        for p in Self.pairs {
            let c = StatePlane.inverse(x: p.x, y: p.y)
            #expect(abs(c.latitude - p.lat) < 0.00002)
            #expect(abs(c.longitude - p.lon) < 0.00002)
        }
    }
}

struct SuspensionTests {
    @Test func parsesBundledCalendar() throws {
        let url = try #require(Bundle.main.url(forResource: "asp-2027", withExtension: "ics"))
        let days = SuspensionCalendar.parse(ics: try String(contentsOf: url, encoding: .utf8))
        #expect(days["2027-01-01"] != nil)
        #expect(days["2027-01-18"] != nil)
        // A two-day entry covers both days, and its end date is exclusive.
        #expect(days["2027-12-24"] != nil)
        #expect(days["2027-12-25"] != nil)
        #expect(days["2027-12-26"] == nil)
        #expect(days["2027-01-19"] == nil)
        #expect(days["2027-12-25"]?.contains("Christmas") == true)
    }

    @Test func parsesLiveStatus() {
        let json = """
          { "totalcount": "1", "date" : "12/25/2026", "results": [ { "CalendarName" : "Alternate Side Parking",
            "CalendarDetailMessage" : "Alternate side parking and meters are suspended for Christmas Day.",
            "CalendarDetailStatus" : "SUSPENDED" } ] }
        """
        let status = SuspensionCalendar.parseLive(Data(json.utf8))
        #expect(status?.suspended == true)
        #expect(AppStore.shortReason(status?.message ?? "") == "Christmas Day")
    }
}

struct ScheduleTests {
    let rule = CleaningRule(weekdays: [2, 5], startMinute: 540, endMinute: 630) // Mon & Thu 9–10:30
    var option: CurbOption {
        CurbOption(street: "West 81 Street", side: "N", fromStreet: nil, toStreet: nil, rule: rule,
                   distanceFeet: 40, signLatitude: 0, signLongitude: 0)
    }

    @Test func nextWindow() {
        // Saturday Jan 9 2027 → Monday Jan 11.
        let next = Schedule.nextActive(for: rule, after: nyDate(2027, 1, 9, 12), suspensions: [:])
        #expect(next?.start == nyDate(2027, 1, 11, 9))
        #expect(next?.end == nyDate(2027, 1, 11, 10, 30))
    }

    @Test func windowInProgressCounts() {
        let next = Schedule.nextActive(for: rule, after: nyDate(2027, 1, 11, 9, 45), suspensions: [:])
        #expect(next?.start == nyDate(2027, 1, 11, 9))
    }

    @Test func skipsSuspendedDay() {
        // Monday Jan 18 2027 is MLK Day.
        let suspensions = ["2027-01-18": "Martin Luther King, Jr. Day"]
        let next = Schedule.nextActive(for: rule, after: nyDate(2027, 1, 15, 12), suspensions: suspensions)
        #expect(next?.start == nyDate(2027, 1, 21, 9))
    }

    @Test func remindersForNormalWeek() {
        let now = nyDate(2027, 1, 9, 12)
        let planned = Schedule.reminders(for: option, settings: ReminderSettings(), suspensions: [:], now: now)
        let evening = planned.first { $0.id == "asp-evening-2027-01-11" }
        let lead = planned.first { $0.id == "asp-lead-2027-01-11" }
        #expect(evening?.fireDate == nyDate(2027, 1, 10, 20))
        #expect(evening?.title == "Move your car by 9:00 AM tomorrow")
        #expect(lead?.fireDate == nyDate(2027, 1, 11, 8))
        #expect(planned.allSatisfy { $0.fireDate > now })
    }

    @Test func suspendedDayGetsGoodNewsOnly() {
        let now = nyDate(2027, 1, 15, 12)
        let planned = Schedule.reminders(
            for: option, settings: ReminderSettings(), suspensions: ["2027-01-18": "Martin Luther King, Jr. Day"], now: now)
        #expect(planned.contains { $0.id == "asp-suspended-2027-01-18" })
        #expect(!planned.contains { $0.id == "asp-evening-2027-01-18" })
        #expect(!planned.contains { $0.id == "asp-lead-2027-01-18" })
        #expect(planned.contains { $0.id == "asp-lead-2027-01-21" })
    }

    @Test func parkedInsideWarningWindow() {
        // 8:30 on a cleaning Monday: the one-hour warning has passed, cleaning hasn't started.
        let now = nyDate(2027, 1, 11, 8, 30)
        let planned = Schedule.reminders(for: option, settings: ReminderSettings(), suspensions: [:], now: now)
        let lead = planned.first { $0.id == "asp-lead-2027-01-11" }
        #expect(lead?.title == "Street cleaning starts at 9:00 AM")
        #expect(lead.map { $0.fireDate.timeIntervalSince(now) < 10 } == true)
    }
}

struct SignGroupingTests {
    @Test func groupsBySideAndRule() {
        let car = CLLocationCoordinate2D(latitude: 40.7837, longitude: -73.9755)
        let p = StatePlane.forward(car)
        func row(_ side: String, _ text: String, dx: Double, dy: Double) -> SignService.Row {
            SignService.Row(on_street: "WEST   81 STREET", from_street: "AMSTERDAM AVENUE", to_street: "COLUMBUS AVENUE",
                            side_of_street: side, sign_description: text,
                            sign_x_coord: String(Int(p.x + dx)), sign_y_coord: String(Int(p.y + dy)))
        }
        let north = "NO PARKING (SANITATION BROOM SYMBOL) MONDAY THURSDAY 11AM-12:30PM <->"
        let south = "NO PARKING (SANITATION BROOM SYMBOL) TUESDAY FRIDAY 11AM-12:30PM <->"
        let options = SignService.options(
            from: [row("N", north, dx: 100, dy: 20), row("N", north, dx: 30, dy: 20), row("S", south, dx: 50, dy: -40),
                   row("S", south, dx: 900, dy: 0)],
            near: car, radiusFeet: 300, curbLine: { _ in nil })
        #expect(options.count == 2)
        #expect(options[0].side == "N")
        #expect(options[0].street == "West 81 Street")
        #expect(abs(options[0].distanceFeet - 36) < 2)
        #expect(options[1].rule.weekdays == [3, 6])
    }
}

/// Hits the city's live services. Run with TEST_RUNNER_SWEEP_LIVE=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SWEEP_LIVE"] == "1"))
struct LiveDataTests {
    @Test func signsNearUpperWestSide() async throws {
        let options = try await SignService.nearby(CLLocationCoordinate2D(latitude: 40.78365, longitude: -73.97560))
        #expect(!options.isEmpty)
        #expect(options.allSatisfy { $0.distanceFeet <= 600 && !$0.rule.weekdays.isEmpty })
    }

    @Test func ticketsAndTowsDecode() async throws {
        // A placeholder plate: the requests must succeed and decode, whatever they find.
        let plate = Plate(number: "ABC1234", state: "NY")
        let tickets = try await TicketService.tickets(for: plate)
        #expect(tickets.allSatisfy { $0.issueDate != nil })
        _ = try await TicketService.towCases(for: plate)
    }

    @Test func liveStatusAndCalendar() async throws {
        let christmas = NYC.calendar.date(from: DateComponents(year: 2026, month: 12, day: 25))!
        let status = await SuspensionCalendar.liveStatus(for: christmas)
        #expect(status?.suspended == true)
        let data = try await HTTP.data(from: SuspensionCalendar.calendarURL(year: 2027))
        #expect(SuspensionCalendar.parse(ics: String(decoding: data, as: UTF8.self)).count >= 40)
    }
}

struct RiskLayerTests {
    @Test func keyMatchesBuildScript() {
        // Value printed by tools/build_risk.py for the same text.
        #expect(RiskLayer.key(street: "West 81 Street", from: "Amsterdam Avenue", to: "Columbus Avenue", side: "N")
            == 8_237_776_606_183_342_224)
    }

    @Test func bundledLayerAnswersForAKnownBlock() throws {
        let layer = RiskLayer.shared
        #expect(layer.isAvailable)
        let sign = StatePlane.inverse(x: 990_900, y: 224_850)
        let option = CurbOption(
            street: "West 81 Street", side: "N", fromStreet: "Amsterdam Avenue", toStreet: "Columbus Avenue",
            rule: CleaningRule(weekdays: [2, 5], startMinute: 660, endMinute: 750), distanceFeet: 10,
            signLatitude: sign.latitude, signLongitude: sign.longitude)
        let risk = try #require(layer.risk(for: option))
        #expect(risk.overall > 0.05)
        #expect(risk.seasonal.count == 4)
        #expect((0...4).contains(risk.level(in: .winter)))
    }

    @Test func drawsBlocksOnlyWhenZoomedIn() {
        let centre = CLLocationCoordinate2D(latitude: 40.7837, longitude: -73.9755)
        let near = RiskLayer.shared.segments(
            in: .init(center: centre, span: .init(latitudeDelta: 0.006, longitudeDelta: 0.006)), season: .winter)
        let far = RiskLayer.shared.segments(
            in: .init(center: centre, span: .init(latitudeDelta: 0.3, longitudeDelta: 0.3)), season: .winter)
        #expect(near.count > 20)
        #expect(far.isEmpty)
    }

    @Test func wording() {
        #expect(BlockRisk.weeklyText(1.6, daysPerWeek: 2) == "about 3.2 tickets a week")
        #expect(BlockRisk.weeklyText(1.0, daysPerWeek: 1) == "about 1 ticket a week")
        #expect(BlockRisk.weeklyText(0.25, daysPerWeek: 1) == "about 1 ticket every 4 weeks")
        #expect(BlockRisk.weeklyText(0.8, daysPerWeek: 1) == "about 0.8 tickets a week")
        #expect(BlockRisk.briefWeeklyText(0.06, daysPerWeek: 1) == "1 ticket every 17 weeks")
        #expect(BlockRisk.briefWeeklyText(1.15, daysPerWeek: 2) == "2.3 tickets/week")
        #expect(BlockRisk.briefWeeklyText(0.001, daysPerWeek: 1) == "almost no tickets")
        let risk = BlockRisk(overall: 1, seasonal: [1.5, 1, 0.6, 1], medianMinutes: 8, p90Minutes: 26, cuts: [0.1, 0.4, 1, 2.5])
        #expect(risk.level(in: .winter) == 3)
        #expect(risk.level(in: .summer) == 2)
        #expect(risk.seasonNote(.winter) == "That's heavier than the rest of the year.")
        #expect(risk.seasonNote(.summer) == "That's lighter than the rest of the year.")
        #expect(risk.seasonNote(.fall) == nil)
        #expect(risk.timingText(for: CleaningRule(weekdays: [2], startMinute: 660, endMinute: 750))
            == "Half are written by 11:08 AM, most by 11:26 AM.")
    }

    /// Tickets per week allow for the cleaning days lost to holidays and suspensions.
    @Test func weeklyAllowsForSuspendedDays() {
        var risk = BlockRisk(overall: 1, seasonal: [1.5, 1, 0.6, 1], medianMinutes: nil, p90Minutes: nil, cuts: [0.1, 0.4, 1, 2.5])
        #expect(risk.weekly(daysPerWeek: 2) == 2)
        risk.share = [0.8, 0.5, 0.9, 0.9, 0.9]
        #expect(abs(risk.weekly(daysPerWeek: 2) - 1.6) < 1e-9)
        #expect(abs(risk.weekly(in: .winter, daysPerWeek: 2) - 1.5) < 1e-9)
        // The shipped data says what share of posted cleaning days were held.
        #expect(RiskLayer.shared.cleaningDayShare.allSatisfy { $0 > 0.4 && $0 < 1 })
    }
}

struct SideDetectionTests {
    private func option(_ side: String, curb: Double) -> CurbOption {
        CurbOption(street: "West 81 Street", side: side, fromStreet: nil, toStreet: nil,
                   rule: CleaningRule(weekdays: [2], startMinute: 540, endMinute: 630),
                   distanceFeet: curb, curbDistanceFeet: curb, signLatitude: 0, signLongitude: 0)
    }

    @Test func picksTheClearlyNearerSide() {
        #expect(SignService.confidentSide([option("N", curb: 6), option("S", curb: 30)])?.side == "N")
    }

    @Test func asksWhenThePinIsMidRoad() {
        #expect(SignService.confidentSide([option("N", curb: 16), option("S", curb: 20)]) == nil)
        #expect(SignService.confidentSide([option("N", curb: 70), option("S", curb: 120)]) == nil)
    }

    @Test func measuresToTheLineOfSignsNotTheNearestSign() {
        // Signs 200 ft apart along the block; the car is midway and 8 ft off the line.
        let d = SignService.curbDistance(from: (100, 8), through: [(0, 0), (200, 0)])
        #expect(abs(d - 8) < 0.01)
    }
}

struct KaneStreetRegressionTests {
    /// Kane St by Hicks St in Brooklyn. Each side has a single sign on record there, the north
    /// side's plotted on the south curb. The app once chose Hicks St (Wednesday), then the
    /// wrong side of Kane (Monday), for a car on the south side (Friday).
    private func nearestSide(x: Double, y: Double) -> CurbOption? {
        func row(_ on: String, _ from: String, _ to: String, _ side: String, _ day: String, _ x: Int, _ y: Int) -> SignService.Row {
            SignService.Row(on_street: on, from_street: from, to_street: to, side_of_street: side,
                            sign_description: "NO PARKING (SANITATION BROOM SYMBOL) \(day) 9AM-10:30AM <->",
                            sign_x_coord: String(x), sign_y_coord: String(y))
        }
        return SignService.options(from: [
            row("KANE STREET", "HICKS STREET", "TIFFANY PLACE", "S", "FRIDAY", 984_101, 189_743),
            row("KANE STREET", "HICKS STREET", "COLUMBIA STREET", "N", "MONDAY", 983_865, 189_842),
            row("HICKS STREET", "DE GRAW STREET", "KANE STREET", "E", "WEDNESDAY", 984_232, 189_619),
            row("HICKS STREET", "DE GRAW STREET", "KANE STREET", "E", "WEDNESDAY", 984_196, 189_521),
            row("HICKS STREET", "BALTIC STREET", "KANE STREET", "W", "MONDAY", 984_239, 189_737),
        ], near: StatePlane.inverse(x: x, y: y), radiusFeet: 500).first
    }

    @Test func southSideOfKaneIsFriday() {
        let side = nearestSide(x: 984_182, y: 189_717)
        #expect(side?.street == "Kane Street")
        #expect(side?.side == "S")
        #expect(side?.rule.weekdays == [6])
    }

    @Test func northSideOfKaneIsMonday() {
        let side = nearestSide(x: 984_192, y: 189_741)
        #expect(side?.street == "Kane Street")
        #expect(side?.side == "N")
        #expect(side?.rule.weekdays == [2])
    }

    @Test func bundledDataFindsTheBlockWithoutTheNetwork() throws {
        let south = try #require(RiskLayer.shared.options(near: StatePlane.inverse(x: 984182, y: 189717))?.first)
        #expect(south.street == "Kane Street")
        #expect(south.side == "S")
        #expect(south.rule.weekdays == [6])
        #expect(south.rule.startMinute == 540 && south.rule.endMinute == 630)
        let north = try #require(RiskLayer.shared.options(near: StatePlane.inverse(x: 984192, y: 189741))?.first)
        #expect(north.side == "N")
        #expect(north.rule.weekdays == [2])
        #expect(RiskLayer.shared.typeNames.count == 4)
        #expect(RiskLayer.shared.typeRates(for: south)?.count == 4)
        #expect(RiskLayer.shared.risk(for: south) != nil)
        // Nothing within reach in the middle of the harbour.
        #expect(RiskLayer.shared.options(near: .init(latitude: 40.66, longitude: -74.05))?.isEmpty == true)
        #expect(DataFiles.bundledVersion > 20_260_000)
    }

    @Test func signWording() {
        #expect(CleaningRule(weekdays: [3], startMinute: 480, endMinute: 660).signDayLines == ["Tuesday"])
        #expect(CleaningRule(weekdays: [3], startMinute: 480, endMinute: 660).signHours == "8am - 11am")
        #expect(CleaningRule(weekdays: [3, 6], startMinute: 540, endMinute: 630).signDayLines == ["Tuesday", "Friday"])
        #expect(CleaningRule(weekdays: [3, 6], startMinute: 540, endMinute: 630).signHours == "9am - 10:30am")
        #expect(CleaningRule(weekdays: [2, 4, 6], startMinute: 0, endMinute: 180).signDayLines == ["Mon Wed Fri"])
        #expect(CleaningRule(weekdays: [2, 4, 6], startMinute: 0, endMinute: 180).signHours == "Midnight - 3am")
        #expect(CleaningRule(weekdays: [2, 3, 4, 5, 6, 7], startMinute: 450, endMinute: 480).signDayLines == ["Except Sunday"])
    }
}

struct DataManifestTests {
    /// The placeholder published until there is newer data: it must decode and offer nothing.
    @Test func emptyManifestMeansNothingNewer() throws {
        let manifest = try JSONDecoder().decode(DataFiles.Manifest.self, from: Data(#"{"version": 0, "files": []}"#.utf8))
        #expect(manifest.version == 0)
        #expect(manifest.files.isEmpty)
        #expect(manifest.version <= DataFiles.bundledVersion)
        #expect(DataFiles.manifestURL?.host() == "www.gxlabs.co")
    }
}

struct CityBoundsTests {
    @Test func boroughsAreInsideAndOtherCitiesAreNot() {
        #expect(NYC.contains(NYC.defaultCenter))
        #expect(NYC.contains(CLLocationCoordinate2D(latitude: 40.5120, longitude: -74.2490)))   // Tottenville, Staten Island
        #expect(NYC.contains(CLLocationCoordinate2D(latitude: 40.9030, longitude: -73.8500)))   // Wakefield, the Bronx
        #expect(NYC.contains(CLLocationCoordinate2D(latitude: 40.7400, longitude: -73.7100)))   // Glen Oaks, Queens
        #expect(!NYC.contains(CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.0090))) // Cupertino
        #expect(!NYC.contains(CLLocationCoordinate2D(latitude: 39.9526, longitude: -75.1652)))  // Philadelphia
        #expect(!NYC.contains(CLLocationCoordinate2D(latitude: 41.0534, longitude: -73.5387)))  // Stamford
    }
}
