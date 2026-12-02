import Foundation

/// The service can cap the credit list. Only its available count describes the whole balance.
struct CodexResetCredits: Codable, Equatable {
    let availableCount: Int
    let expirations: [Date]

    var earliestExpiry: Date? { expirations.min() }
    var hasAllExpirations: Bool { expirations.count == availableCount }
}

/// Both the usage summary and the credit details endpoint supply available_count.
struct CodexResetCreditReport: Decodable {
    private let availableCount: Int
    private let credits: [Credit]?

    private enum CodingKeys: String, CodingKey { case availableCount, credits }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        availableCount = try values.decode(Int.self, forKey: .availableCount)
        credits = try? values.decode([Credit].self, forKey: .credits)
    }

    private struct Credit: Decodable {
        let id: String?
        let status: String?
        let expiresAt: String?

        private enum CodingKeys: String, CodingKey { case id, status, expiresAt }

        init(from decoder: Decoder) {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            id = try? values?.decode(String.self, forKey: .id)
            status = try? values?.decode(String.self, forKey: .status)
            expiresAt = try? values?.decode(String.self, forKey: .expiresAt)
        }
    }

    func balance(at now: Date, parseDate: (String?) -> Date?) -> CodexResetCredits? {
        guard availableCount >= 0 else { return nil }
        var seen = Set<String>()
        let dates = (credits ?? []).compactMap { credit -> Date? in
            guard credit.status == "available", let id = credit.id, !id.isEmpty,
                  let date = parseDate(credit.expiresAt), date > now,
                  seen.insert(id).inserted else { return nil }
            return date
        }
        return CodexResetCredits(availableCount: availableCount, expirations: dates.count <= availableCount ? dates : [])
    }
}
