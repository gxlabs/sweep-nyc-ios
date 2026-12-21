import CoreLocation
import Foundation

/// Looks up street cleaning signs near a coordinate from NYC DOT's
/// "Parking Regulation Locations and Signs" dataset on NYC Open Data.
enum SignService {
    static let endpoint = URL(string: "https://data.cityofnewyork.us/resource/nfid-uabd.json")!

    struct Row: Decodable {
        var on_street: String?
        var from_street: String?
        var to_street: String?
        var side_of_street: String?
        var sign_description: String?
        var sign_x_coord: String?
        var sign_y_coord: String?
    }

    /// A curb further than this from the pin is some other street, not where the car is.
    static let maxCurbDistanceFeet = 120.0

    /// Sides of the street within reach of the car, nearest first.
    static func nearby(_ coordinate: CLLocationCoordinate2D) async throws -> [CurbOption] {
        // The app ships every block side's rule and curb line, so this normally needs no request.
        if let local = RiskLayer.shared.options(near: coordinate) { return local }
        // Wide enough to catch a long block whose only signs are near its corners.
        let radius = 600.0
        return options(from: try await fetch(coordinate, radiusFeet: radius), near: coordinate, radiusFeet: radius)
    }

    static func fetch(_ coordinate: CLLocationCoordinate2D, radiusFeet: Double, limit: Int = 1000) async throws -> [Row] {
        let p = StatePlane.forward(coordinate)
        let box = "sign_x_coord between \(Int(p.x - radiusFeet)) and \(Int(p.x + radiusFeet))"
            + " and sign_y_coord between \(Int(p.y - radiusFeet)) and \(Int(p.y + radiusFeet))"
            + " and sign_description like '%BROOM%'"
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "$select", value: "on_street,from_street,to_street,side_of_street,sign_description,sign_x_coord,sign_y_coord"),
            URLQueryItem(name: "$where", value: box),
            URLQueryItem(name: "$limit", value: String(limit)),
        ]
        return try await HTTP.json([Row].self, from: components.url!)
    }

    /// Groups raw sign rows into one option per street + side + rule.
    ///
    /// Each side's distance is measured to its curb line: the same line the map draws, when
    /// `curbLine` knows it, otherwise the line through the signs found here.
    static func options(
        from rows: [Row], near coordinate: CLLocationCoordinate2D, radiusFeet: Double,
        curbLine: (CurbOption) -> (a: (x: Double, y: Double), b: (x: Double, y: Double))? = { RiskLayer.shared.curbLineFeet(for: $0) }
    ) -> [CurbOption] {
        let car = StatePlane.forward(coordinate)
        var best: [String: CurbOption] = [:]
        var points: [String: [(x: Double, y: Double)]] = [:]
        for row in rows {
            guard let description = row.sign_description, let rule = SignParser.parse(description),
                  let street = row.on_street, let side = row.side_of_street,
                  let x = row.sign_x_coord.flatMap(Double.init), let y = row.sign_y_coord.flatMap(Double.init)
            else { continue }
            let distance = ((x - car.x) * (x - car.x) + (y - car.y) * (y - car.y)).squareRoot()
            guard distance <= radiusFeet else { continue }
            let position = StatePlane.inverse(x: x, y: y)
            let option = CurbOption(
                street: tidy(street), side: side.uppercased(),
                fromStreet: row.from_street.map(tidy), toStreet: row.to_street.map(tidy),
                rule: rule, distanceFeet: distance,
                signLatitude: position.latitude, signLongitude: position.longitude)
            points[option.id, default: []].append((x, y))
            if let existing = best[option.id], existing.distanceFeet <= distance { continue }
            best[option.id] = option
        }
        let options = best.values.map { option -> CurbOption in
            var option = option
            if let line = curbLine(option) {
                option.curbDistanceFeet = curbDistance(from: car, through: [line.a, line.b])
            } else {
                option.curbDistanceFeet = curbDistance(from: car, through: points[option.id] ?? [])
            }
            return option
        }
        return Array(options
            .filter { ($0.curbDistanceFeet ?? $0.distanceFeet) <= maxCurbDistanceFeet }
            .sorted { ($0.curbDistanceFeet ?? $0.distanceFeet) < ($1.curbDistanceFeet ?? $1.distanceFeet) }
            .prefix(6))
    }

    /// Distance from a point to the line of signs along one side of a block.
    static func curbDistance(from p: (x: Double, y: Double), through signs: [(x: Double, y: Double)]) -> Double {
        guard let first = signs.first else { return .infinity }
        func point(_ a: (x: Double, y: Double)) -> Double { ((a.x - p.x) * (a.x - p.x) + (a.y - p.y) * (a.y - p.y)).squareRoot() }
        guard signs.count > 1 else { return point(first) }
        // Order the signs along the block, then measure to each stretch between neighbours.
        let spreadX = signs.map(\.x).max()! - signs.map(\.x).min()!
        let spreadY = signs.map(\.y).max()! - signs.map(\.y).min()!
        let ordered = signs.sorted { spreadX >= spreadY ? $0.x < $1.x : $0.y < $1.y }
        var best = Double.infinity
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            let length2 = dx * dx + dy * dy
            guard length2 > 0 else { best = min(best, point(a)); continue }
            let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length2))
            best = min(best, point((a.x + t * dx, a.y + t * dy)))
        }
        return best
    }

    /// The side the pin is clearly on, or nil when it sits too close to the middle of the road to tell.
    static func confidentSide(_ options: [CurbOption]) -> CurbOption? {
        guard let nearest = options.first, let d1 = nearest.curbDistanceFeet, d1 <= 45 else { return nil }
        guard options.count > 1 else { return d1 <= 25 ? nearest : nil }
        let d2 = options[1].curbDistanceFeet ?? .infinity
        return d2 - d1 >= 14 ? nearest : nil
    }

    /// "WEST   81 STREET" → "West 81 Street".
    static func tidy(_ name: String) -> String {
        name.split(separator: " ").map { word in
            word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }.joined(separator: " ")
    }
}

enum HTTP {
    struct StatusError: LocalizedError {
        var code: Int
        var errorDescription: String? { "The city's data service returned an error (\(code))." }
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func data(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("SweepNYC-iOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw StatusError(code: http.statusCode)
        }
        return data
    }

    static func json<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
        try JSONDecoder().decode(type, from: try await data(from: url))
    }
}
