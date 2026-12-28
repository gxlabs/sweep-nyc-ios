import SQLite3
import CoreLocation
import MapKit
import SwiftUI

enum Season: Int, CaseIterable {
    case winter, spring, summer, fall

    static func of(_ date: Date) -> Season {
        switch NYC.calendar.component(.month, from: date) {
        case 12, 1, 2: .winter
        case 3...5: .spring
        case 6...8: .summer
        default: .fall
        }
    }

    var name: String { ["winter", "spring", "summer", "fall"][rawValue] }
}

/// How heavily one side of one block is ticketed for street cleaning.
struct BlockRisk: Equatable {
    /// Tickets written per cleaning day, all year.
    var overall: Double
    /// Tickets per cleaning day by season (winter, spring, summer, fall).
    var seasonal: [Double]
    /// Minutes after cleaning starts by which half / 90% of tickets are written.
    var medianMinutes: Int?
    var p90Minutes: Int?
    /// Rate cut points for levels 1…4.
    var cuts: [Double]
    /// The share of posted cleaning days that are held, holidays and suspensions taken out:
    /// all year, then by season. Turns tickets per cleaning day into tickets per week.
    var share: [Double] = [1, 1, 1, 1, 1]

    func rate(in season: Season) -> Double { seasonal[season.rawValue] }

    /// Tickets per week on a block cleaned `daysPerWeek` days a week; `season` nil means all year.
    func weekly(in season: Season? = nil, daysPerWeek: Int) -> Double {
        let index = season.map { $0.rawValue + 1 } ?? 0
        return (season.map(rate(in:)) ?? overall) * Double(max(daysPerWeek, 1)) * (share.count > index ? share[index] : 1)
    }

    /// 0 (rarely ticketed) … 4 (heaviest quarter of ticketed blocks).
    func level(in season: Season) -> Int { Self.level(rate(in: season), cuts: cuts) }

    static func level(_ rate: Double, cuts: [Double]) -> Int {
        cuts.reduce(0) { $0 + (rate >= $1 ? 1 : 0) }
    }

    static let levelNames = ["Very low", "Low", "Medium", "High", "Very high"]

    /// Tickets per week, given tickets per cleaning day and how many cleaning days a week the block has:
    /// "about 2.3 tickets a week", "about 1 ticket every 17 weeks", "almost no tickets".
    static func weeklyText(_ perCleaningDay: Double, daysPerWeek: Int) -> String {
        let weekly = perCleaningDay * Double(max(daysPerWeek, 1))
        if weekly < 0.02 { return "almost no tickets" }
        if weekly >= 0.67 { return "about \(number(weekly)) ticket\(number(weekly) == "1" ? "" : "s") a week" }
        return "about 1 ticket every \(Int((1 / weekly).rounded())) weeks"
    }

    /// The same, as short as it goes: "2.3 tickets/week", "1 ticket every 17 weeks", "almost none".
    static func briefWeeklyText(_ perCleaningDay: Double, daysPerWeek: Int) -> String {
        let weekly = perCleaningDay * Double(max(daysPerWeek, 1))
        if weekly < 0.02 { return "almost no tickets" }
        if weekly >= 0.67 { return "\(number(weekly)) ticket\(number(weekly) == "1" ? "" : "s")/week" }
        return "1 ticket every \(Int((1 / weekly).rounded())) weeks"
    }

    private static func number(_ value: Double) -> String {
        value >= 9.5 ? String(Int(value.rounded())) : String(format: "%.1f", value).replacingOccurrences(of: ".0", with: "")
    }

    /// One line on how this season compares with the rest of the year, when it clearly differs.
    func seasonNote(_ season: Season) -> String? {
        guard overall >= 0.1 else { return nil }
        let ratio = rate(in: season) / overall
        if ratio >= 1.25 { return "That's heavier than the rest of the year." }
        if ratio <= 0.75 { return "That's lighter than the rest of the year." }
        return nil
    }

    /// "Half are written by 11:08 AM, most by 11:26 AM."
    func timingText(for rule: CleaningRule) -> String? {
        guard let medianMinutes, let p90Minutes else { return nil }
        func clock(_ offset: Int) -> String {
            let minute = (rule.startMinute + offset) % 1440
            let h24 = minute / 60, h = h24 % 12 == 0 ? 12 : h24 % 12
            return String(format: "%d:%02d %@", h, minute % 60, h24 < 12 ? "AM" : "PM")
        }
        return "Half are written by \(clock(medianMinutes)), most by \(clock(p90Minutes))."
    }
}

/// A curb line to draw on the map, coloured by ticket rate.
struct RiskSegment: Identifiable {
    var id: Int
    var coordinates: [CLLocationCoordinate2D]
    var level: Int
}

/// Ticket rates per block side, read from sweep.gpkg (built by tools/build_risk.py).
final class RiskLayer {
    static let shared = RiskLayer()
    /// The ticket records the layer was built from.
    static let periodText = "July 2025 to November 2026"

    private struct Record {
        var x1: Int32, y1: Int32, x2: Int32, y2: Int32
        var key: UInt64
        var rates: [UInt16]     // overall + four seasons, ×100; 0xFFFF = unknown
        var median: UInt8, p90: UInt8
    }

    private static let cell = 1000.0   // feet

    private(set) var cuts: [Double] = [0.1, 0.4, 1, 2.5]
    /// See `BlockRisk.share`. All ones for a data file that doesn't say.
    private(set) var cleaningDayShare: [Double] = [1, 1, 1, 1, 1]
    private var records: [Record] = []
    private var grid: [Int64: [Int32]] = [:]
    private var byKey: [UInt64: [Int32]] = [:]
    // Who each record is, so the block under the pin is found without the network.
    private struct Face {
        var on: UInt16, from: UInt16, to: UInt16
        var side: String
        var rules: [UInt16]
        var types: [UInt16]     // tickets per week ×100 for each of `typeNames`; 0xFFFF = unknown
    }
    private var faces: [Face] = []
    private var names: [String] = []
    private var rules: [CleaningRule] = []
    /// The other ticket types that have their own map layer, in file order.
    private(set) var typeNames: [String] = []
    /// Level cut points for each of those types, in tickets per week.
    private(set) var typeCuts: [[Double]] = []

    /// Map coordinates of every line, worked out once when the layer loads.
    private var coordinates: [[CLLocationCoordinate2D]] = []

    var isAvailable: Bool { !records.isEmpty }

    /// Reads sweep.gpkg, a GeoPackage (SQLite) built by tools/build_risk.py: one row per block side
    /// in `block_sides`, its posted windows in `cleaning_rules`, and the map's ticket layers in `layers`.
    init(url: URL? = DataFiles.url("sweep.gpkg")) {
        var db: OpaquePointer?
        guard let url, sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return
        }
        defer { sqlite3_close(db) }

        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { each(statement) }
        }
        func text(_ statement: OpaquePointer, _ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        /// A rate column as hundredths; NULL (street not in ticket records) becomes 0xFFFF.
        func rate(_ statement: OpaquePointer, _ column: Int32) -> UInt16 {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return 0xFFFF }
            return UInt16(min(65534, max(0, (sqlite3_column_double(statement, column) * 100).rounded())))
        }

        // The ticket layers: street cleaning first (seasonal), then whatever other types the file carries.
        var typeColumns: [String] = []
        rows("SELECT title, rate_column, seasonal, cuts FROM layers ORDER BY sort") { row in
            let cutPoints = text(row, 3).split(separator: ",").compactMap { Double($0) }
            let column = text(row, 1)
            // Column names go into SQL below: accept plain identifiers only.
            guard cutPoints.count == 4, column.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return }
            if sqlite3_column_int(row, 2) != 0 {
                cuts = cutPoints
            } else {
                typeNames.append(text(row, 0))
                typeCuts.append(cutPoints)
                typeColumns.append(column)
            }
        }

        rows("SELECT value FROM metadata WHERE key = 'cleaning_day_share'") { row in
            let shares = text(row, 0).split(separator: ",").compactMap { Double($0) }
            if shares.count == 5, shares.allSatisfy({ $0 > 0 && $0 <= 1 }) { cleaningDayShare = shares }
        }

        var nameIDs: [String: UInt16] = [:]
        func nameID(_ raw: String) -> UInt16 {
            let name = SignService.tidy(raw)
            if let id = nameIDs[name] { return id }
            names.append(name)
            nameIDs[name] = UInt16(names.count - 1)
            return UInt16(names.count - 1)
        }
        var indexOfFID: [Int64: Int] = [:]
        let extra = typeColumns.map { ", " + $0 }.joined()
        rows("""
            SELECT fid, geom, street, from_street, to_street, side, cleaning, cleaning_winter, cleaning_spring,
                   cleaning_summer, cleaning_fall, ticket_median_min, ticket_p90_min\(extra)
            FROM block_sides ORDER BY fid
            """) { row in
            // GeoPackage geometry: 8-byte header (no envelope), then a little-endian WKB LineString.
            let length = Int(sqlite3_column_bytes(row, 1))
            guard let blob = sqlite3_column_blob(row, 1), length >= 8 + 9 + 32, names.count < 65_000 else { return }
            let bytes = UnsafeRawBufferPointer(start: blob, count: length)
            let points = Int(bytes.loadUnaligned(fromByteOffset: 13, as: UInt32.self))
            guard bytes[0] == 0x47, bytes[1] == 0x50, bytes[3] & 0x0F == 1, points >= 2, length >= 17 + points * 16 else { return }
            func coordinate(_ offset: Int) -> Int32 { Int32(bytes.loadUnaligned(fromByteOffset: offset, as: Double.self).rounded()) }
            let last = 17 + (points - 1) * 16
            let record = Record(
                x1: coordinate(17), y1: coordinate(25), x2: coordinate(last), y2: coordinate(last + 8),
                key: 0, rates: (6...10).map { rate(row, Int32($0)) },
                median: sqlite3_column_type(row, 11) == SQLITE_NULL ? 255 : UInt8(clamping: sqlite3_column_int(row, 11)),
                p90: sqlite3_column_type(row, 12) == SQLITE_NULL ? 255 : UInt8(clamping: sqlite3_column_int(row, 12)))
            let street = text(row, 2), from = text(row, 3), to = text(row, 4), side = text(row, 5)
            let index = records.count
            indexOfFID[sqlite3_column_int64(row, 0)] = index
            var keyed = record
            keyed.key = Self.key(street: street, from: from, to: to, side: side)
            records.append(keyed)
            faces.append(Face(on: nameID(street), from: nameID(from), to: nameID(to), side: side, rules: [],
                              types: (0..<typeColumns.count).map { rate(row, Int32(13 + $0)) }))
            byKey[keyed.key, default: []].append(Int32(index))
            if record.x1 != record.x2 || record.y1 != record.y2 {
                let mx = (Double(record.x1) + Double(record.x2)) / 2, my = (Double(record.y1) + Double(record.y2)) / 2
                grid[Self.cellKey(mx, my), default: []].append(Int32(index))
            }
        }

        // Posted windows, most common on the block first. Days are "MO,TH"; CleaningRule counts 1 = Sunday.
        let dayNumbers = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
        var ruleIDs: [CleaningRule: UInt16] = [:]
        rows("SELECT block_fid, days, start_minute, end_minute FROM cleaning_rules ORDER BY block_fid, rank") { row in
            guard let index = indexOfFID[sqlite3_column_int64(row, 0)] else { return }
            let days = Set(text(row, 1).split(separator: ",").compactMap { dayNumbers[String($0)] })
            guard !days.isEmpty else { return }
            let rule = CleaningRule(weekdays: days, startMinute: Int(sqlite3_column_int(row, 2)), endMinute: Int(sqlite3_column_int(row, 3)))
            if ruleIDs[rule] == nil {
                rules.append(rule)
                ruleIDs[rule] = UInt16(rules.count - 1)
            }
            faces[index].rules.append(ruleIDs[rule]!)
        }

        coordinates = records.map {
            [StatePlane.inverse(x: Double($0.x1), y: Double($0.y1)), StatePlane.inverse(x: Double($0.x2), y: Double($0.y2))]
        }
    }

    /// The block sides at a point, nearest curb first, straight from the bundled data.
    /// Nil when that data isn't available.
    func options(near coordinate: CLLocationCoordinate2D) -> [CurbOption]? {
        guard !faces.isEmpty else { return nil }
        let p = StatePlane.forward(coordinate)
        let cx = Int((p.x / Self.cell).rounded(.down)), cy = Int((p.y / Self.cell).rounded(.down))
        var best: [String: CurbOption] = [:]
        for x in cx - 2...cx + 2 {
            for y in cy - 2...cy + 2 {
                for index in grid[Int64(x) << 32 | Int64(y) & 0xFFFF_FFFF] ?? [] {
                    let r = records[Int(index)], face = faces[Int(index)]
                    let d = SignService.curbDistance(
                        from: p, through: [(Double(r.x1), Double(r.y1)), (Double(r.x2), Double(r.y2))])
                    guard d <= SignService.maxCurbDistanceFeet else { continue }
                    let middle = StatePlane.inverse(x: (Double(r.x1) + Double(r.x2)) / 2, y: (Double(r.y1) + Double(r.y2)) / 2)
                    for (rank, rule) in face.rules.enumerated() {
                        let from = names[Int(face.from)], to = names[Int(face.to)]
                        let option = CurbOption(
                            street: names[Int(face.on)], side: face.side,
                            fromStreet: from.isEmpty ? nil : from, toStreet: to.isEmpty ? nil : to,
                            rule: rules[Int(rule)], distanceFeet: d,
                            // The block's most-posted rule first.
                            curbDistanceFeet: d + Double(rank) * 0.01,
                            signLatitude: middle.latitude, signLongitude: middle.longitude)
                        if let existing = best[option.id], (existing.curbDistanceFeet ?? 0) <= (option.curbDistanceFeet ?? 0) { continue }
                        best[option.id] = option
                    }
                }
            }
        }
        return Array(best.values.sorted { ($0.curbDistanceFeet ?? 0) < ($1.curbDistanceFeet ?? 0) }.prefix(6))
    }

    /// Tickets per week on a block side for each of `typeNames` (nil where unknown).
    /// The legend's "All tickets" choice: street cleaning plus every other ticket type.
    var allKind: Int { typeNames.count + 1 }
    /// Level cut points for all tickets together, per week.
    static let allCuts: [Double] = [0.2, 0.6, 1.5, 4]

    /// Tickets of every kind per week on one block side; `season` nil means all year.
    /// Only street cleaning tickets are known by season: the other types are all-year figures.
    private func weeklyTotal(at index: Int, season: Season?) -> Double? {
        var total = 0.0, known = false
        let column = season.map { $0.rawValue + 1 } ?? 0
        let rate = records[index].rates[column]
        if rate != 0xFFFF {
            let days = faces[index].rules.first.map { rules[Int($0)].weekdays.count } ?? 1
            total += Double(rate) / 100 * Double(max(days, 1)) * cleaningDayShare[column]
            known = true
        }
        for type in faces[index].types where type != 0xFFFF {
            total += Double(type) / 100
            known = true
        }
        return known ? total : nil
    }

    func weeklyTotal(for option: CurbOption, season: Season?) -> Double? {
        let key = Self.key(street: option.street, from: option.fromStreet, to: option.toStreet, side: option.side)
        let sign = StatePlane.forward(option.signCoordinate)
        guard !faces.isEmpty,
              let best = byKey[key]?.min(by: { distance(records[Int($0)], sign) < distance(records[Int($1)], sign) })
        else { return nil }
        return weeklyTotal(at: Int(best), season: season)
    }

    func typeRates(for option: CurbOption) -> [Double?]? {
        let key = Self.key(street: option.street, from: option.fromStreet, to: option.toStreet, side: option.side)
        let sign = StatePlane.forward(option.signCoordinate)
        guard !faces.isEmpty,
              let best = byKey[key]?.min(by: { distance(records[Int($0)], sign) < distance(records[Int($1)], sign) })
        else { return nil }
        return faces[Int(best)].types.map { $0 == 0xFFFF ? nil : Double($0) / 100 }
    }

    private static func cellKey(_ x: Double, _ y: Double) -> Int64 {
        Int64((x / cell).rounded(.down)) << 32 | Int64((y / cell).rounded(.down)) & 0xFFFF_FFFF
    }

    // MARK: Lookup for one block side

    static func key(street: String, from: String?, to: String?, side: String) -> UInt64 {
        let text = [street, from ?? "", to ?? "", side].map { $0.uppercased() }.joined(separator: "|")
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return hash
    }

    func risk(for option: CurbOption) -> BlockRisk? {
        let key = Self.key(street: option.street, from: option.fromStreet, to: option.toStreet, side: option.side)
        guard let matches = byKey[key], !matches.isEmpty else { return nil }
        // The same street names can repeat across boroughs: take the one nearest the sign.
        let sign = StatePlane.forward(option.signCoordinate)
        let best = matches.min { a, b in distance(records[Int(a)], sign) < distance(records[Int(b)], sign) }!
        return risk(records[Int(best)])
    }

    /// The curb line for a block side in State Plane feet.
    func curbLineFeet(for option: CurbOption) -> (a: (x: Double, y: Double), b: (x: Double, y: Double))? {
        let key = Self.key(street: option.street, from: option.fromStreet, to: option.toStreet, side: option.side)
        let sign = StatePlane.forward(option.signCoordinate)
        guard let best = byKey[key]?.min(by: { distance(records[Int($0)], sign) < distance(records[Int($1)], sign) })
        else { return nil }
        let r = records[Int(best)]
        guard r.x1 != r.x2 || r.y1 != r.y2 else { return nil }
        return ((Double(r.x1), Double(r.y1)), (Double(r.x2), Double(r.y2)))
    }

    /// The curb line for a block side, for highlighting it on the map.
    func curbLine(for option: CurbOption) -> [CLLocationCoordinate2D]? {
        guard let line = curbLineFeet(for: option) else { return nil }
        return [StatePlane.inverse(x: line.a.x, y: line.a.y), StatePlane.inverse(x: line.b.x, y: line.b.y)]
    }

    private func distance(_ r: Record, _ p: (x: Double, y: Double)) -> Double {
        let dx = (Double(r.x1) + Double(r.x2)) / 2 - p.x, dy = (Double(r.y1) + Double(r.y2)) / 2 - p.y
        return dx * dx + dy * dy
    }

    private func risk(_ r: Record) -> BlockRisk? {
        guard r.rates[0] != 0xFFFF else { return nil }
        return BlockRisk(
            overall: Double(r.rates[0]) / 100, seasonal: r.rates[1...4].map { Double($0) / 100 },
            medianMinutes: r.median == 255 ? nil : Int(r.median), p90Minutes: r.p90 == 255 ? nil : Int(r.p90),
            cuts: cuts, share: cleaningDayShare)
    }

    // MARK: Map layer

    /// Every drawable block side for the whole city as six overlays: first the sides with no ticket
    /// data or almost no tickets of this kind (drawn grey, level -1), then one per risk level.
    /// Safe to call off the main thread: the layer doesn't change after it loads.
    func overlays(kind: Int, season: Season?) -> [MKMultiPolyline] {
        var byLevel = [[MKPolyline]](repeating: [], count: 6)
        for index in records.indices {
            let r = records[index]
            guard r.x1 != r.x2 || r.y1 != r.y2 else { continue }
            var level = -1
            if kind == 0 {
                let rate = r.rates[season.map { $0.rawValue + 1 } ?? 0]
                if rate != 0xFFFF { level = BlockRisk.level(Double(rate) / 100, cuts: cuts) }
            } else if kind == allKind {
                if let weekly = weeklyTotal(at: index, season: season), weekly >= 0.02 {
                    level = BlockRisk.level(weekly, cuts: Self.allCuts)
                }
            } else if kind - 1 < typeCuts.count, kind - 1 < faces[index].types.count {
                let rate = faces[index].types[kind - 1]
                // Blocks with almost none of this ticket type stay grey, to keep the map readable.
                if rate != 0xFFFF, rate >= 2 { level = BlockRisk.level(Double(rate) / 100, cuts: typeCuts[kind - 1]) }
            }
            byLevel[min(level, 4) + 1].append(MKPolyline(coordinates: coordinates[index], count: 2))
        }
        return byLevel.map { MKMultiPolyline($0) }
    }

    // MARK: Area layer (prototype)

    /// Zoomed out past this (degrees of latitude), the block lines give way to areas.
    static let areaSpan: Double = 0.045

    /// Hexagon size in feet (centre to corner) for a map this tall, or nil while blocks are shown.
    static func areaRadius(span: Double) -> Double? {
        span < areaSpan ? nil : 900
    }

    /// The city as hexagons coloured by the average ticket rate of the block sides inside each:
    /// one overlay per risk level. Hexagons with fewer than six block sides with data are left out.
    func areaOverlays(kind: Int, season: Season?, radius: Double) -> [MKMultiPolygon] {
        struct Hex: Hashable { var q: Int, r: Int }
        var sums: [Hex: (total: Double, count: Int)] = [:]
        let root3 = 3.0.squareRoot()
        for index in records.indices {
            let record = records[index]
            guard record.x1 != record.x2 || record.y1 != record.y2 else { continue }
            let value: Double
            if kind == 0 {
                let rate = record.rates[season.map { $0.rawValue + 1 } ?? 0]
                guard rate != 0xFFFF else { continue }
                value = Double(rate) / 100
            } else if kind == allKind {
                guard let weekly = weeklyTotal(at: index, season: season) else { continue }
                value = weekly
            } else {
                guard kind - 1 < faces[index].types.count, faces[index].types[kind - 1] != 0xFFFF else { continue }
                value = Double(faces[index].types[kind - 1]) / 100
            }
            // Pointy-top hexagons in axial coordinates, rounded through cube coordinates.
            let x = (Double(record.x1) + Double(record.x2)) / 2, y = (Double(record.y1) + Double(record.y2)) / 2
            let fq = (root3 / 3 * x - y / 3) / radius, fr = (2.0 / 3 * y) / radius
            var q = fq.rounded(), r = fr.rounded()
            let z = (-fq - fr).rounded()
            let dq = abs(q - fq), dr = abs(r - fr), dz = abs(z + fq + fr)
            if dq > dr, dq > dz { q = -r - z } else if dr > dz { r = -q - z }
            let hex = Hex(q: Int(q), r: Int(r))
            let sum = sums[hex] ?? (0, 0)
            sums[hex] = (sum.total + value, sum.count + 1)
        }
        let cutPoints = kind == 0 ? cuts : kind == allKind ? Self.allCuts : kind - 1 < typeCuts.count ? typeCuts[kind - 1] : cuts
        var byLevel = [[MKPolygon]](repeating: [], count: 5)
        for (hex, sum) in sums where sum.count >= 6 {
            let cx = radius * root3 * (Double(hex.q) + Double(hex.r) / 2), cy = radius * 1.5 * Double(hex.r)
            let corners = (0..<6).map { corner -> CLLocationCoordinate2D in
                let angle = (30 + 60 * Double(corner)) * .pi / 180
                return StatePlane.inverse(x: cx + radius * cos(angle), y: cy + radius * sin(angle))
            }
            let level = BlockRisk.level(sum.total / Double(sum.count), cuts: cutPoints)
            byLevel[min(level, 4)].append(MKPolygon(coordinates: corners, count: 6))
        }
        return byLevel.map { MKMultiPolygon($0) }
    }

    /// Widest map (degrees of latitude, about 4 miles) that still shows the lines.
    static let maxSpan: Double = 0.24

    /// `kind` 0 is street cleaning; 1 and up are `typeNames`, where blocks with almost no tickets are left out.
    func segments(in region: MKCoordinateRegion, season: Season, kind: Int = 0, limit: Int = 1200) -> [RiskSegment] {
        guard isAvailable, region.span.latitudeDelta < Self.maxSpan else { return [] }
        let corners = [(-1.0, -1.0), (-1, 1), (1, -1), (1, 1)].map { sy, sx in
            StatePlane.forward(CLLocationCoordinate2D(
                latitude: region.center.latitude + sy * region.span.latitudeDelta / 2,
                longitude: region.center.longitude + sx * region.span.longitudeDelta / 2))
        }
        let minX = corners.map(\.x).min()!, maxX = corners.map(\.x).max()!
        let minY = corners.map(\.y).min()!, maxY = corners.map(\.y).max()!
        var result: [RiskSegment] = []
        for cx in Int((minX / Self.cell).rounded(.down)) - 1...Int((maxX / Self.cell).rounded(.down)) + 1 {
            for cy in Int((minY / Self.cell).rounded(.down)) - 1...Int((maxY / Self.cell).rounded(.down)) + 1 {
                for index in grid[Int64(cx) << 32 | Int64(cy) & 0xFFFF_FFFF] ?? [] {
                    let r = records[Int(index)]
                    let level: Int
                    if kind == 0 {
                        let rate = r.rates[season.rawValue + 1]
                        guard rate != 0xFFFF else { continue }
                        level = BlockRisk.level(Double(rate) / 100, cuts: cuts)
                    } else {
                        guard Int(index) < faces.count, kind - 1 < faces[Int(index)].types.count else { continue }
                        let rate = faces[Int(index)].types[kind - 1]
                        guard rate != 0xFFFF, rate >= 2 else { continue }
                        level = BlockRisk.level(Double(rate) / 100, cuts: typeCuts[kind - 1])
                    }
                    guard
                          Double(max(r.x1, r.x2)) >= minX, Double(min(r.x1, r.x2)) <= maxX,
                          Double(max(r.y1, r.y2)) >= minY, Double(min(r.y1, r.y2)) <= maxY else { continue }
                    result.append(RiskSegment(
                        id: Int(index),
                        coordinates: coordinates[Int(index)],
                        level: level))
                }
            }
        }
        // When there are too many, keep the busiest blocks.
        return result.count > limit ? Array(result.sorted { $0.level > $1.level }.prefix(limit)) : result
    }

    // MARK: Colours

    /// One orange ramp, stepped separately for light and dark maps so the low end stays visible on both.
    static func color(level: Int, dark: Bool) -> Color {
        let light: [UInt32] = [0xE88A45, 0xD36A20, 0xAE4E14, 0x85390D, 0x5C2607]
        let darkRamp: [UInt32] = [0xB25117, 0xD86C25, 0xEF9159, 0xF7B88C, 0xFDDFC8]
        // Level -1: no ticket data, or almost no tickets of the kind shown.
        if level < 0 { return dark ? Color(white: 0.55) : Color(white: 0.6) }
        let hex = (dark ? darkRamp : light)[min(level, 4)]
        return Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Busier blocks are also drawn thicker, so the map doesn't rely on colour alone.
    /// Thinner when the map is zoomed out, so neighbouring blocks don't merge.
    static func lineWidth(level: Int, zoomedOut: Bool = false) -> CGFloat {
        (2 + CGFloat(max(level, 0)) * 0.6) * (zoomedOut ? 0.55 : 1)
    }
}
