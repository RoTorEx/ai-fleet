import AppKit
import Foundation

enum TerminalApplication: String, CaseIterable {
    case systemDefault, iTerm

    var title: String { self == .systemDefault ? "System Default" : "iTerm2" }

    func resolve(defaultApplication: () -> URL?, applicationByID: (String) -> URL?) -> URL? {
        switch self {
        case .systemDefault: return defaultApplication() ?? applicationByID("com.apple.Terminal")
        case .iTerm: return applicationByID("com.googlecode.iterm2")
        }
    }

    private struct LaunchError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    func open(_ executable: URL, arguments: [String] = [], name: String, forceColor: Bool = false) async throws {
        let workspace = NSWorkspace.shared
        let files = FileManager.default
        let command = files.temporaryDirectory.appendingPathComponent("AI Fleet-\(UUID().uuidString).command")
        let script = Self.commandScript(executable, arguments: arguments, forceColor: forceColor)
        let terminalName = self == .iTerm ? "iTerm2" : "the default terminal"
        do {
            try Data(script.utf8).write(to: command, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
            guard let terminal = resolve(defaultApplication: { workspace.urlForApplication(toOpen: command) },
                applicationByID: workspace.urlForApplication(withBundleIdentifier:)) else {
                throw LaunchError(message: "Could not find \(terminalName).")
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try await workspace.open([command], withApplicationAt: terminal, configuration: configuration)
        } catch {
            try? files.removeItem(at: command)
            if let failure = error as? LaunchError { throw failure }
            throw LaunchError(message: "\(name) could not open in \(terminalName).")
        }
    }

    static func commandScript(_ executable: URL, arguments: [String], forceColor: Bool = false) -> String {
        let invocation = ([executable.path] + arguments).map(ClaudeProfileLaunch.shellQuote).joined(separator: " ")
        return """
        #!/bin/sh
        /bin/rm -f -- "$0"
        cd "$HOME" || exit 1
        \(forceColor ? "unset NO_COLOR\n" : "")exec \(invocation)
        """ + "\n"
    }
}

@MainActor
final class FleetIntegrations {
    enum Integration: String, CaseIterable {
        case lens = "Lens"
        case grist = "Grist"

        var executable: URL? {
            executable(in: FileManager.default.homeDirectoryForCurrentUser,
                       search: ProviderInstallDetector.executableURL(named:))
        }

        func executable(in home: URL, search: ([String]) -> URL?) -> URL? {
            let name = rawValue.lowercased()
            let installed = home.appendingPathComponent(".toolbelt/\(name)/bin/\(name)")
            if FileManager.default.isExecutableFile(atPath: installed.path) { return installed }
            return search([name])
        }
    }

    private struct LaunchError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let shared = FleetIntegrations()
    private let gristPage = URL(string: "http://127.0.0.1:4680/")!
    private var gristProcess: Process?

    func open(_ integration: Integration) async throws {
        switch integration {
        case .lens:
            guard let executable = integration.executable else { throw LaunchError(message: "Lens is not installed.") }
            try await AppSettings.shared.terminalApplication.open(executable, name: integration.rawValue, forceColor: true)
        case .grist:
            if !(await gristIsReady()) { try await startGrist() }
            guard NSWorkspace.shared.open(gristPage) else {
                throw LaunchError(message: "The browser could not open Grist.")
            }
        }
    }

    private func gristIsReady() async -> Bool {
        let url = gristPage.appendingPathComponent("api")
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 0.5)
        guard let (body, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, response.url == url else { return false }
        return body.starts(with: "Grist: the user's list of tasks in work".utf8)
    }

    private func startGrist() async throws {
        if gristProcess?.isRunning != true {
            guard let executable = Integration.grist.executable else {
                throw LaunchError(message: "Grist is not installed.")
            }
            let process = Process()
            process.executableURL = executable
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            gristProcess = process
        }
        for _ in 0..<20 {
            if await gristIsReady() { return }
            if gristProcess?.isRunning != true { break }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        throw LaunchError(message: "Grist could not start on port 4680.")
    }
}
