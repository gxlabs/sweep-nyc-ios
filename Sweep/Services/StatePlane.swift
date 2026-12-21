import CoreLocation
import Foundation

/// Converts between latitude/longitude and the New York Long Island State Plane
/// grid (EPSG:2263, US survey feet) that NYC DOT publishes sign positions in.
enum StatePlane {
    private static let a = 6_378_137.0                      // GRS80 semi-major axis, metres
    private static let f = 1 / 298.257222101
    private static let e = (2 * f - f * f).squareRoot()
    private static let feetPerMetre = 3937.0 / 1200.0
    private static let falseEasting = 300_000.0             // metres
    private static let lat0 = radians(40 + 10.0 / 60)
    private static let lon0 = radians(-74)
    private static let lat1 = radians(41 + 2.0 / 60)
    private static let lat2 = radians(40 + 40.0 / 60)

    private static let n: Double = (log(m(lat1)) - log(m(lat2))) / (log(t(lat1)) - log(t(lat2)))
    private static let bigF: Double = m(lat1) / (n * pow(t(lat1), n))
    private static let rho0: Double = a * bigF * pow(t(lat0), n)

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
    private static func m(_ phi: Double) -> Double { cos(phi) / (1 - e * e * sin(phi) * sin(phi)).squareRoot() }
    private static func t(_ phi: Double) -> Double {
        tan(.pi / 4 - phi / 2) / pow((1 - e * sin(phi)) / (1 + e * sin(phi)), e / 2)
    }

    /// Latitude/longitude → (x, y) in feet.
    static func forward(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        let rho = a * bigF * pow(t(radians(c.latitude)), n)
        let theta = n * (radians(c.longitude) - lon0)
        let x = falseEasting + rho * sin(theta)
        let y = rho0 - rho * cos(theta)
        return (x * feetPerMetre, y * feetPerMetre)
    }

    /// (x, y) in feet → latitude/longitude.
    static func inverse(x: Double, y: Double) -> CLLocationCoordinate2D {
        let dx = x / feetPerMetre - falseEasting
        let dy = rho0 - y / feetPerMetre
        let rho = (dx * dx + dy * dy).squareRoot()
        let tPrime = pow(rho / (a * bigF), 1 / n)
        let theta = atan2(dx, dy)
        var phi = .pi / 2 - 2 * atan(tPrime)
        for _ in 0..<8 {
            phi = .pi / 2 - 2 * atan(tPrime * pow((1 - e * sin(phi)) / (1 + e * sin(phi)), e / 2))
        }
        return CLLocationCoordinate2D(latitude: phi * 180 / .pi, longitude: (theta / n + lon0) * 180 / .pi)
    }
}
