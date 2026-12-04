import Foundation

struct AppConfig: Codable {
    var kimiApiKey: String?

    static let `default` = AppConfig(kimiApiKey: nil)

    private static var url: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("AI Fleet", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    private static var directoryURL: URL {
        url.deletingLastPathComponent()
    }

    private static func protectLocalCredentials() {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    static func load() -> AppConfig {
        guard (try? CodexTerminalLaunch.checkPath(url)) != nil,
              let data = ProviderFile.read(url) else { return .default }
        protectLocalCredentials()
        return (try? JSONDecoder().decode(AppConfig.self, from: data)) ?? .default
    }

    func save() {
        do {
            try CodexTerminalLaunch.checkPath(Self.url)
            try FileManager.default.createDirectory(
                at: Self.directoryURL,
                withIntermediateDirectories: true
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: Self.directoryURL.path
            )
            let data = try JSONEncoder().encode(self)
            try CodexTerminalLaunch.atomicWrite(data, to: Self.url, mode: 0o600)
        } catch {
            // Silent: missing config is fine.
        }
    }

    var resolvedKimiKey: String? {
        if let key = kimiApiKey, !key.isEmpty { return key }
        return ProcessInfo.processInfo.environment["KIMI_API_KEY"]
    }
}
