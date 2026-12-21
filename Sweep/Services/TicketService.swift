import Foundation

/// Tickets and boot/tow cases for a plate, from NYC Open Data.
enum TicketService {
    static let violationsEndpoint = URL(string: "https://data.cityofnewyork.us/resource/nc67-uf89.json")!
    static let towEndpoint = URL(string: "https://data.cityofnewyork.us/resource/qmh3-uvgq.json")!
    static let payURL = URL(string: "https://a836-citypay.nyc.gov/citypay/Parking")!
    /// The Department of Finance page for fighting a ticket (online, by mail or in person).
    static let disputeURL = URL(string: "https://www.nyc.gov/site/finance/vehicles/dispute-a-ticket.page")!

    struct ViolationRow: Decodable {
        struct Image: Decodable { var url: String? }
        var summons_number: String?
        var issue_date: String?
        var violation: String?
        var fine_amount: String?
        var amount_due: String?
        var county: String?
        var violation_status: String?
        var summons_image: Image?
    }

    struct TowRow: Decodable {
        var case_number: String?
        var case_status: String?
        var boot_date: String?
        var tow_y_n: String?
        var total_amount_owed: String?
    }

    static func tickets(for plate: Plate) async throws -> [Ticket] {
        let rows = try await HTTP.json([ViolationRow].self, from: url(violationsEndpoint, plate: plate, limit: 1000))
        return tickets(from: rows, plate: plate)
    }

    static func tickets(from rows: [ViolationRow], plate: Plate) -> [Ticket] {
        let parser = NYC.formatter("MM/dd/yyyy")
        return rows.compactMap { row in
            guard let summons = row.summons_number else { return nil }
            return Ticket(
                summons: summons, plate: plate.number, state: plate.state,
                issueDate: row.issue_date.flatMap(parser.date(from:)),
                issueDateText: row.issue_date ?? "",
                violation: (row.violation ?? "Violation").capitalized,
                fine: Double(row.fine_amount ?? "") ?? 0,
                amountDue: Double(row.amount_due ?? "") ?? 0,
                county: row.county, status: row.violation_status?.capitalized,
                imageURL: row.summons_image?.url.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) })
        }
        .sorted { ($0.issueDate ?? .distantPast) > ($1.issueDate ?? .distantPast) }
    }

    static func towCases(for plate: Plate) async throws -> [TowCase] {
        let rows = try await HTTP.json([TowRow].self, from: url(towEndpoint, plate: plate, limit: 50))
        return rows.compactMap { row in
            guard let number = row.case_number else { return nil }
            return TowCase(
                caseNumber: number, plate: plate.number, state: plate.state,
                status: row.case_status ?? "Open", bootDate: row.boot_date,
                towed: (row.tow_y_n ?? "N").uppercased() == "Y",
                amountOwed: Double(row.total_amount_owed ?? "") ?? 0)
        }
        .sorted { ($0.bootDate ?? "") > ($1.bootDate ?? "") }
    }

    private static func url(_ endpoint: URL, plate: Plate, limit: Int) -> URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "plate", value: plate.number),
            URLQueryItem(name: "state", value: plate.state),
            URLQueryItem(name: "$limit", value: String(limit)),
        ]
        return components.url!
    }

    /// "abc 1234" → "ABC1234".
    static func normalize(_ plate: String) -> String {
        plate.uppercased().filter { $0.isLetter || $0.isNumber }
    }
}
