import Foundation

/// A provider may report a total without details for every credit.
struct ResetCredits: Codable, Equatable {
    enum Kind: String, Codable {
        case full, fable, session, weekly

        var title: String {
            switch self {
            case .full: return "Full reset"
            case .fable: return "Fable reset"
            case .session: return "5h reset"
            case .weekly: return "7d reset"
            }
        }
    }

    struct Grant: Codable, Equatable {
        var count = 1
        var kind: Kind? = nil
        let expiresAt: Date?
    }

    let availableCount: Int
    let grants: [Grant]

    var expirations: [Date] { grants.compactMap(\.expiresAt) }
    var earliestExpiry: Date? { expirations.min() }
    var hasAllExpirations: Bool { grants.filter { $0.expiresAt != nil }.reduce(0) { $0 + $1.count } == availableCount }

    init(availableCount: Int, expirations: [Date]) {
        self.availableCount = availableCount
        grants = expirations.map { Grant(expiresAt: $0) }
    }

    init?(grants: [Grant]) {
        var total = 0
        for grant in grants {
            let (sum, overflow) = total.addingReportingOverflow(grant.count)
            guard grant.count > 0, !overflow else { return nil }
            total = sum
        }
        availableCount = total
        self.grants = grants
    }

    private enum CodingKeys: String, CodingKey { case availableCount, grants, expirations }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        availableCount = try values.decode(Int.self, forKey: .availableCount)
        if let reported = try values.decodeIfPresent([Grant].self, forKey: .grants) {
            grants = reported
        } else {
            grants = try values.decode([Date].self, forKey: .expirations).map { Grant(expiresAt: $0) }
        }
        guard availableCount >= 0, let count = Self(grants: grants)?.availableCount, count <= availableCount else {
            throw DecodingError.dataCorruptedError(forKey: .availableCount, in: values, debugDescription: "Invalid reset credit count")
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(availableCount, forKey: .availableCount)
        try values.encode(grants, forKey: .grants)
        try values.encode(expirations, forKey: .expirations)
    }
}
