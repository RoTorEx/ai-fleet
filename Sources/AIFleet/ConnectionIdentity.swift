import Foundation

struct ConnectionIdentity: Codable, Hashable {
    let email: String
    let organizationID: String?
    let providerUserID: String?

    init(email: String, organizationID: String?, providerUserID: String? = nil) {
        self.email = Self.normalize(email)
        self.organizationID = organizationID
        self.providerUserID = providerUserID
    }
    init?(status: ProviderStatus) {
        guard status.authentication == .signedIn, let email = status.account?.email,
              !Self.normalize(email).isEmpty else { return nil }
        self.email = Self.normalize(email)
        organizationID = status.account?.organizationID
        providerUserID = status.account?.providerUserID
    }
    static func normalize(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    func matches(_ other: ConnectionIdentity) -> Bool {
        email == other.email && (organizationID == nil || organizationID == other.organizationID)
            && (providerUserID == nil || providerUserID == other.providerUserID)
    }
}
