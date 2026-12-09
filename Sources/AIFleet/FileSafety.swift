import Darwin
import Foundation

enum FileSafety {
    enum Failure: LocalizedError {
        case redirectedPath, writeFailed, activeProcesses([Int32]), inventoryUnavailable

        var errorDescription: String? {
            switch self {
            case .redirectedPath:
                return "A launch path is redirected. No account was changed."
            case .writeFailed:
                return "Could not write local configuration safely."
            case .activeProcesses(let pids):
                return "Active Fleet sessions are still running (PIDs: \(pids.map(String.init).joined(separator: ", "))). Stop them in Processes, then retry."
            case .inventoryUnavailable:
                return "Could not verify running sessions for this credential home."
            }
        }
    }

    static func support(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/AI Fleet")
    }

    static func checkPath(_ url: URL) throws {
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path else {
            throw CodexTerminalLaunch.Failure.redirectedPath
        }
        // Foundation may leave dangling links unresolved. Inspect each existing component too.
        var component = URL(fileURLWithPath: "/")
        for name in url.standardizedFileURL.pathComponents.dropFirst() {
            component.appendPathComponent(name)
            var info = stat()
            if lstat(component.path, &info) != 0 {
                guard errno == ENOENT else { throw CodexTerminalLaunch.Failure.preparationFailed }
                break
            }
            if info.st_mode & S_IFMT == S_IFLNK,
               !FileManager.default.fileExists(atPath: component.path) {
                throw CodexTerminalLaunch.Failure.redirectedPath
            }
        }
    }

    static func atomicWrite(_ data: Data, to url: URL, mode: Int, replacingExisting: Bool = true) throws {
        try checkPath(url)
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let staging = url.deletingLastPathComponent().appendingPathComponent(".fleet-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staging) }
        guard manager.createFile(atPath: staging.path, contents: data, attributes: [.posixPermissions: mode]) else {
            throw CodexTerminalLaunch.Failure.preparationFailed
        }
        let result = replacingExisting ? rename(staging.path, url.path) : renamex_np(staging.path, url.path, UInt32(RENAME_EXCL))
        guard result == 0 else { throw CodexTerminalLaunch.Failure.preparationFailed }
    }

    /// Refuses login/logout mutations while a Launch-in-Terminal session marker is still live for `home`.
    static func checkActiveSessionMarkers(in home: URL) throws {
        let directory = home.appendingPathComponent("FleetSessions")
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path else {
            throw CodexCredentialSwitch.Failure.unsafePath
        }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "pid" {
            guard file.standardizedFileURL.path == file.resolvingSymlinksInPath().path else {
                throw CodexCredentialSwitch.Failure.unsafePath
            }
            let lines = try String(contentsOf: file).split(whereSeparator: { $0.isNewline })
            guard let first = lines.first, let pid = Int32(first), pid > 1, lines.count <= 2 else {
                throw CodexAuthenticationError.inventoryUnavailable
            }
            if lines.count == 2, let current = CodexProcessControl.startIdentity(pid), current != String(lines[1]) { continue }
            if kill(pid, 0) == 0 || errno == EPERM { throw CodexAuthenticationError.activeProcesses([pid]) }
        }
    }
}

/// Advisory per-provider file lock coordinating switches and explicit launches; closes on exec or exit.
final class ProviderTransitionLock {
    let descriptor: Int32

    init(provider: String, home: URL, exclusive: Bool) throws {
        let folder = FileSafety.support(home: home).appendingPathComponent("SwitchLocks")
        try FileSafety.checkPath(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent(provider + ".lock")
        try FileSafety.checkPath(file)
        descriptor = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CodexProcessControl.Failure.inventory }
        guard flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            close(descriptor)
            throw CodexAuthenticationError.busy
        }
    }

    deinit { close(descriptor) }
}
