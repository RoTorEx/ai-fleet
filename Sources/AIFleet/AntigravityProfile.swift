import Darwin
import Foundation

/// Per-launch storage for the vendor CLI. The regular agy login uses macOS Keychain.
enum AntigravityProfile {
    static let providerID = "antigravity"
    static let dataDirectory = "antigravity-cli"
    static let tokenFile = "antigravity-oauth-token"
    static let fileStorageKey = "AGY_CLI_FORCE_FILE_TOKEN_STORAGE"
    static let nativeSignOutArguments = ["--prompt-interactive", "/logout"]
    private static let storageMessage = "Using file-based token storage because \(fileStorageKey) is set"

    struct IsolationUnavailable: LocalizedError {
        var errorDescription: String? { "This Antigravity CLI could not confirm separate file storage. Update agy to use this profile." }
    }

    static func environment(inheriting source: [String: String], isolated: Bool) -> [String: String] {
        var environment = source
        for key in ProviderConnection.global(providerID).overrideKeys { environment.removeValue(forKey: key) }
        if isolated { environment[fileStorageKey] = "1" }
        return environment
    }

    /// The CLI takes the parent Gemini directory and the name of the app data directory.
    static func arguments(directory: URL, acp: Bool = false) -> [String] {
        let parent = directory.deletingLastPathComponent().path
        if acp { return ["--gemini-dir", parent, "--app-data-dir", dataDirectory] }
        return ["--gemini_dir", parent, "--app_data_dir", dataDirectory]
    }

    static func validate(directory: URL) throws {
        guard directory.lastPathComponent == dataDirectory else { throw ProviderTerminalLaunch.Failure.invalidProfile }
        try CodexTerminalLaunch.checkPath(directory)
        try CodexTerminalLaunch.checkPath(directory.appendingPathComponent(tokenFile))
        try CodexTerminalLaunch.checkPath(directory.appendingPathComponent("settings.json"))
    }

    static func clearLogin(directory: URL, home: URL) throws {
        let container = directory.deletingLastPathComponent()
        let profiles = CodexTerminalLaunch.support(home: home).appendingPathComponent("ProviderProfiles/\(providerID)")
        guard container.deletingLastPathComponent().path == profiles.path, FleetAccount.isValidID(container.lastPathComponent) else {
            throw ProviderTerminalLaunch.Failure.invalidProfile
        }
        let transition = try ProviderTransitionLock(provider: providerID, home: home, exclusive: true)
        defer { withExtendedLifetime(transition) {} }
        try validate(directory: directory)
        try CodexCredentialSwitch.checkLegacyConsumers(directory)
        let token = directory.appendingPathComponent(tokenFile)
        if unlink(token.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// An agy update can change its environment options. Verify the storage choice with the
    /// read-only usage command in a fresh directory before starting authentication or a TUI.
    static func requireIsolation(executable: URL, environment: [String: String]) throws {
        try withScratchDirectory { scratch in
            _ = try readUsage(executable: executable, directory: scratch.appendingPathComponent(dataDirectory),
                              log: scratch.appendingPathComponent("usage.log"), environment: environment)
        }
    }

    static func scopedUsage(executable: URL, directory: URL) throws -> (data: Data, error: Data, exitCode: Int32) {
        try validate(directory: directory)
        return try withScratchDirectory { scratch in
            try readUsage(executable: executable, directory: directory, log: scratch.appendingPathComponent("usage.log"),
                          environment: environment(inheriting: ProcessInfo.processInfo.environment, isolated: true))
        }
    }

    private static func readUsage(executable: URL, directory: URL, log: URL, environment: [String: String]) throws
        -> (data: Data, error: Data, exitCode: Int32) {
        let args = arguments(directory: directory) + ["--log-file", log.path, "usage", "--json"]
        guard let result = LocalCommandReader.readWithError(executableURL: executable, arguments: args,
            timeout: 30, environment: environment),
            let evidence = try? String(contentsOf: log, encoding: .utf8),
            evidence.contains(storageMessage), evidence.contains(" appDataDir=\(directory.path) ") else {
            throw IsolationUnavailable()
        }
        return result
    }

    private static func withScratchDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("AI-Fleet-Antigravity-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        return try body(directory)
    }
}
