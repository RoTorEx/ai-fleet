import Foundation

enum CodexCredentialSwitch {
    enum Failure: LocalizedError {
        case missingLogin, wrongAccount, unsafePath

        var errorDescription: String? {
            switch self {
            case .missingLogin: return "This account has no saved login. Connect it before switching."
            case .wrongAccount: return "The saved credentials belong to a different account."
            case .unsafePath: return "Redirected credential paths cannot be used. No login was changed."
            }
        }
    }

    struct Identity: Equatable { let email: String; let accountID: String }

    static func identity(at url: URL) throws -> Identity {
        try check(url)
        return try identity(data: Data(contentsOf: url))
    }

    private static func identity(data: Data) throws -> Identity {
        guard let auth = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = auth["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty,
              let accountID = tokens["account_id"] as? String, !accountID.isEmpty,
              let email = CodexProfileIdentity.read(auth: auth, accountID: accountID)?.email, !email.isEmpty else {
            throw Failure.missingLogin
        }
        return Identity(email: email.lowercased(), accountID: accountID)
    }

    private static func check(_ url: URL) throws {
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { throw Failure.unsafePath }
    }

    static func checkpoint(shared: URL, saved: URL, expectedEmail: String) throws {
        try FileSafety.checkActiveSessionMarkers(in: saved)
        let source = shared.appendingPathComponent("auth.json")
        try check(source)
        let data = try Data(contentsOf: source)
        guard try identity(data: data).email.caseInsensitiveCompare(expectedEmail) == .orderedSame else {
            throw Failure.wrongAccount
        }
        try FileSafety.atomicWrite(data, to: saved.appendingPathComponent("auth.json"), mode: 0o600)
    }
}
