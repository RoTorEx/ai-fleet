import Foundation

/// Test defaults live in the temporary directory. A plain suite name puts a plist in
/// ~/Library/Preferences that cfprefsd rewrites even after its domain is removed, so test runs
/// left thousands of empty files there; an absolute suite name keeps the file out of it.
enum TestDefaults {
    private static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ai-fleet-test-defaults", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func suite(_ prefix: String) -> String {
        directory.appendingPathComponent("\(prefix)-\(UUID().uuidString)").path
    }

    static func remove(_ suite: String, from defaults: UserDefaults) {
        defaults.removePersistentDomain(forName: suite)
        if suite.hasPrefix("/") { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    }
}
