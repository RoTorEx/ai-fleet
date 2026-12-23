import Foundation

/// The Keychain login that plain `agy` reads (service `gemini`, account `antigravity`).
/// Switch replaces it with the chosen account's login. Every account keeps its own copy in a
/// Fleet file profile, so the login being replaced is saved there first and nothing is lost.
enum AntigravityNativeLogin {
    static let service = "gemini"
    static let account = "antigravity"
    static let prefix = "go-keyring-base64:"
    private static let security = URL(fileURLWithPath: "/usr/bin/security")

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The login record as JSON, or nil when the CLI is signed out.
    static func read() throws -> Data? {
        guard let result = LocalCommandReader.read(executableURL: security,
            arguments: ["find-generic-password", "-s", service, "-a", account, "-w"]) else {
            throw Failure(errorDescription: "The Antigravity login in Keychain could not be read.")
        }
        // 44 is errSecItemNotFound.
        if result.exitCode == 44 { return nil }
        guard result.exitCode == 0, let json = decode(result.data) else {
            throw Failure(errorDescription: "The Antigravity login in Keychain could not be read.")
        }
        return json
    }

    /// Accepts the go-keyring form and plain JSON, and requires a refreshable Google login.
    static func decode(_ data: Data) -> Data? {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let json = text.hasPrefix(prefix) ? Data(base64Encoded: String(text.dropFirst(prefix.count))) : Data(text.utf8)
        guard let json, email(json) != nil else { return nil }
        return json
    }

    static func email(_ json: Data) -> String? {
        guard let record = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let token = record["token"] as? [String: Any],
              (token["refresh_token"] as? String)?.isEmpty == false,
              let email = record["id_token_email"] as? String else { return nil }
        let normalized = ConnectionIdentity.normalize(email)
        return normalized.isEmpty ? nil : normalized
    }

    static func encoded(_ json: Data) -> String { prefix + json.base64EncodedString() }

    /// `security -i` reads the command from standard input, so the token never appears in the
    /// process list. `-U` updates the item the CLI created, keeping its access for `agy`.
    static func write(_ json: Data) throws {
        guard let expected = email(json) else {
            throw Failure(errorDescription: "The saved Antigravity login is incomplete. Sign in again for this account.")
        }
        let process = Process()
        let input = Pipe()
        process.executableURL = security
        process.arguments = ["-i"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let command = "add-generic-password -U -s \(service) -a \(account) -w \"\(encoded(json))\"\n"
        try input.fileHandleForWriting.write(contentsOf: Data(command.utf8))
        try input.fileHandleForWriting.close()
        // Deliberately without a time limit: macOS may ask for the Keychain password here, and
        // the person needs time to answer. The wait is on the thread that started the command.
        process.waitUntilExit()
        guard process.terminationStatus == 0, let stored = try read(), email(stored) == expected, stored == json else {
            throw Failure(errorDescription: "Keychain did not accept the Antigravity login. The previous login is unchanged or saved in AI Fleet.")
        }
    }

    /// Writes a login record into a Fleet profile's token file, owner-only.
    static func save(_ json: Data, to directory: URL) throws {
        try AntigravityProfile.validate(directory: directory)
        let file = directory.appendingPathComponent(AntigravityProfile.tokenFile)
        try FileSafety.atomicWrite(json, to: file, mode: 0o600)
    }

    static func load(from directory: URL) throws -> Data {
        try AntigravityProfile.validate(directory: directory)
        guard let data = ProviderFile.read(directory.appendingPathComponent(AntigravityProfile.tokenFile)),
              let json = decode(data) else {
            throw Failure(errorDescription: "This account's saved Antigravity login is missing. Sign in with Google for it first.")
        }
        return json
    }
}
