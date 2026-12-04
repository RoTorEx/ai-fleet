import AppKit
import CryptoKit
import Foundation

@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    enum State: Equatable {
        case idle
        case checking
        case downloading(String)
        case installing(String)
        case upToDate(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private var task: Task<Void, Never>?

    private init() {}

    var actionTitle: String {
        if case .failed = state { return "Retry update…" }
        return "Update…"
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    func update() {
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer { task = nil }
            await performUpdate()
        }
    }

    private func performUpdate() async {
        var workspaceURL: URL?
        do {
            guard Bundle.main.bundleURL.pathExtension == "app" else {
                throw UpdateError.notInstalledApplication
            }

            state = .checking
            let release = try await ReleaseUpdater.latestRelease()
            let currentVersion = ReleaseUpdater.currentVersion
            guard ReleaseUpdater.isNewer(release.version, than: currentVersion) else {
                state = .upToDate(currentVersion)
                return
            }

            state = .downloading(release.version)
            let download = try await ReleaseUpdater.download(release)
            workspaceURL = download.workspaceURL

            state = .installing(release.version)
            let replacement = try await Task.detached {
                try ReleaseUpdater.prepare(download)
            }.value
            try installAndRelaunch(replacement)
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "Update failed.")
        }

        if let workspaceURL {
            try? FileManager.default.removeItem(at: workspaceURL)
        }
    }

    private func installAndRelaunch(_ replacement: URL) throws {
        let destination = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let parent = destination.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError.installLocationNotWritable
        }

        _ = try FileManager.default.replaceItemAt(
            destination,
            withItemAt: replacement,
            backupItemName: nil,
            options: .usingNewMetadataOnly
        )

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    self.state = .failed("Updated, but relaunch failed: \(error.localizedDescription)")
                } else {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
    }
}

enum ReleaseUpdater {
    private static let repository = "RoTorEx/ai-fleet"
    private static let bundleIdentifier = "dev.ai-fleet"
    private static let maximumArchiveBytes = 64 * 1_048_576
    private static let maximumChecksumBytes = 4096
    private static let maximumExpandedBytes = 192 * 1_048_576
    private static let maximumEntries = 4096

    struct Download: Sendable {
        let version: String
        let workspaceURL: URL
        let archiveURL: URL
        let checksumURL: URL
    }

    struct Release: Sendable {
        let version: String
        let archive: Asset
        let checksum: Asset
    }

    struct Asset: Sendable {
        let name: String
        let browserDownloadURL: URL
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let candidateVersion = AppSemanticVersion(candidate),
              let currentVersion = AppSemanticVersion(current) else { return false }
        return candidateVersion > currentVersion
    }

    static func requireSupportedArchitecture(_ value: String) throws {
        guard value == "aarch64" else { throw UpdateError.appleSiliconRequired }
    }

    static func latestRelease(session: URLSession = .shared) async throws -> Release {
        try requireSupportedArchitecture(architecture)
        // The public release redirect also powers the terminal installer and avoids
        // GitHub's shared unauthenticated API allowance.
        let url = URL(string: "https://github.com/\(repository)/releases/latest")!
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("AI-Fleet/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let response: URLResponse
        do { (_, response) = try await session.data(for: request, delegate: ReleaseRedirects()) }
        catch { throw UpdateError.requestFailed("Update check", error.localizedDescription) }
        try validate(response, operation: "Update check")
        guard let final = response.url, isReleasePage(final) else { throw UpdateError.invalidRelease }
        let tag = final.lastPathComponent
        let version = String(tag.dropFirst())
        guard tag.hasPrefix("v"), isSemanticVersion(version),
              final.path == "/\(repository)/releases/tag/\(tag)" else { throw UpdateError.invalidRelease }
        let basename = "AIFleet-\(tag)-macos-\(architecture).zip"
        let base = "https://github.com/\(repository)/releases/download/\(tag)/"
        return Release(version: version,
            archive: Asset(name: basename, browserDownloadURL: URL(string: base + basename)!),
            checksum: Asset(name: basename + ".sha256", browserDownloadURL: URL(string: base + basename + ".sha256")!))
    }

    static func download(_ release: Release) async throws -> Download {
        let workspaceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AI-Fleet-Update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceURL, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])

        do {
            let checksumURL = try await download(release.checksum, to: workspaceURL, limit: maximumChecksumBytes)
            _ = try checksum(at: checksumURL)
            let archiveURL = try await download(release.archive, to: workspaceURL, limit: maximumArchiveBytes)
            return Download(
                version: release.version,
                workspaceURL: workspaceURL,
                archiveURL: archiveURL,
                checksumURL: checksumURL
            )
        } catch {
            try? FileManager.default.removeItem(at: workspaceURL)
            throw error
        }
    }

    static func prepare(_ download: Download) throws -> URL {
        let expected = try checksum(at: download.checksumURL)
        try checkSize(download.archiveURL, limit: maximumArchiveBytes)
        guard try sha256(of: download.archiveURL) == expected else {
            throw UpdateError.checksumMismatch
        }
        let zipInfo = LocalCommandReader.read(executableURL: URL(fileURLWithPath: "/usr/bin/zipinfo"),
                                              arguments: ["-t", download.archiveURL.path], timeout: 10,
                                              environment: ["LC_ALL": "C"])
        guard let zipInfo, zipInfo.exitCode == 0,
              let summary = String(data: zipInfo.data, encoding: .utf8),
              archiveFits(summary) else { throw UpdateError.invalidArchive }

        let extractionURL = download.workspaceURL.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractionURL, withIntermediateDirectories: false)
        // Keep bsdtar's path and symlink protections enabled for archive extraction.
        try run("/usr/bin/tar", arguments: ["-x", "--no-same-owner", "--mac-metadata", "-f",
                                            download.archiveURL.path, "-C", extractionURL.path])

        let applicationURL = extractionURL.appendingPathComponent("AIFleet.app", isDirectory: true)
        let plistURL = applicationURL.appendingPathComponent("Contents/Info.plist")
        guard applicationURL.resolvingSymlinksInPath() == extractionURL.resolvingSymlinksInPath()
            .appendingPathComponent("AIFleet.app", isDirectory: true),
              plistURL.resolvingSymlinksInPath() == applicationURL.resolvingSymlinksInPath()
                  .appendingPathComponent("Contents/Info.plist"),
              let plistData = ProviderFile.read(plistURL, limit: 65_536),
              let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil)
            as? [String: Any],
              plist["CFBundleIdentifier"] as? String == bundleIdentifier,
              plist["CFBundleShortVersionString"] as? String == download.version else {
            throw UpdateError.invalidApplicationBundle
        }

        try run("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", applicationURL.path])
        return applicationURL
    }

    private static var architecture: String {
        #if arch(arm64)
        return "aarch64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unsupported"
        #endif
    }

    private static func isSemanticVersion(_ version: String) -> Bool {
        AppSemanticVersion(version) != nil
    }

    static func isReleasePage(_ url: URL) -> Bool {
        https(url) && url.host == "github.com" && url.path.hasPrefix("/\(repository)/releases/tag/v")
    }

    static func isAssetURL(_ url: URL, original: URL) -> Bool {
        guard https(url) else { return false }
        if url.host == "github.com" { return url == original }
        return ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host ?? "")
    }

    private static func https(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    static func archiveFits(_ summary: String) -> Bool {
        let fields = summary.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 5, let count = Int(fields[0]), (1...maximumEntries).contains(count),
              fields[1] == "file," || fields[1] == "files,",
              let size = Int(fields[2]), (1...maximumExpandedBytes).contains(size),
              fields[3] == "bytes", fields[4] == "uncompressed," else { return false }
        return true
    }

    private static func checksum(at url: URL) throws -> String {
        guard let text = ProviderFile.text(url, limit: maximumChecksumBytes),
              let field = text.split(whereSeparator: \.isWhitespace).first, field.count == 64,
              field.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw UpdateError.invalidChecksum
        }
        return field.lowercased()
    }

    fileprivate static func checkSize(_ url: URL, limit: Int) throws {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...limit).contains(size) else {
            throw UpdateError.assetSize
        }
    }

    private static func download(_ asset: Asset, to directory: URL, limit: Int) async throws -> URL {
        var request = URLRequest(url: asset.browserDownloadURL)
        request.setValue("AI-Fleet/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let destination = directory.appendingPathComponent(asset.name)
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = ReleaseAssetDownload(original: asset.browserDownloadURL, destination: destination,
                                                limit: limit, continuation: continuation)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForResource = 90
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            session.downloadTask(with: request).resume()
        }
    }

    static func validate(_ response: URLResponse, operation: String) throws {
        guard let http = response as? HTTPURLResponse else { throw UpdateError.requestFailed(operation, "Invalid server response.") }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.httpFailure(operation, http.statusCode)
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ executable: String, arguments: [String]) throws {
        guard let result = LocalCommandReader.readWithError(executableURL: URL(fileURLWithPath: executable),
                                                              arguments: arguments, timeout: 60) else {
            throw UpdateError.validationFailed("The system tool did not finish.")
        }
        guard result.exitCode == 0 else {
            let detail = String(data: result.error, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError.validationFailed(detail)
        }
    }
}

private final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(ReleaseUpdater.isReleasePage) == true ? request : nil)
    }
}

/// URLSession serializes the download delegate callbacks for this session.
private final class ReleaseAssetDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let original: URL
    private let destination: URL
    private let limit: Int
    private let continuation: CheckedContinuation<URL, Error>
    private var result: Result<URL, Error>?

    init(original: URL, destination: URL, limit: Int, continuation: CheckedContinuation<URL, Error>) {
        self.original = original
        self.destination = destination
        self.limit = limit
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { ReleaseUpdater.isAssetURL($0, original: original) } == true ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            result = .failure(UpdateError.assetSize)
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard result == nil else { return }
        result = Result {
            guard let response = downloadTask.response, let url = response.url,
                  ReleaseUpdater.isAssetURL(url, original: original) else { throw UpdateError.invalidRelease }
            try ReleaseUpdater.validate(response, operation: "Release download")
            try ReleaseUpdater.checkSize(location, limit: limit)
            try FileManager.default.moveItem(at: location, to: destination)
            return destination
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        let reason = error?.localizedDescription ?? "The download did not produce a file."
        continuation.resume(with: result ?? .failure(UpdateError.requestFailed("Release download", reason)))
    }
}

struct AppSemanticVersion: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty,
                  part.allSatisfy(\.isNumber),
                  part == "0" || !part.hasPrefix("0") else { return nil }
            return Int(part)
        }
        guard numbers.count == 3 else { return nil }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
    }

    static func < (lhs: AppSemanticVersion, rhs: AppSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

private enum UpdateError: LocalizedError {
    case notInstalledApplication
    case appleSiliconRequired
    case installLocationNotWritable
    case invalidRelease
    case missingReleaseAsset
    case httpFailure(String, Int)
    case requestFailed(String, String)
    case invalidChecksum
    case checksumMismatch
    case assetSize
    case invalidArchive
    case invalidApplicationBundle
    case validationFailed(String?)

    var errorDescription: String? {
        switch self {
        case .appleSiliconRequired:
            return "New AI Fleet releases require Apple Silicon."
        case .notInstalledApplication:
            return "Updates are available from the installed AI Fleet.app."
        case .installLocationNotWritable:
            return "AI Fleet cannot replace the app in its current folder."
        case .invalidRelease:
            return "GitHub returned an invalid release."
        case .missingReleaseAsset:
            return "The latest release has no build for this Mac."
        case .httpFailure(let operation, let code):
            return "\(operation) failed (HTTP \(code)). Retry update."
        case .requestFailed(let operation, let reason):
            return "\(operation) failed: \(reason)"
        case .invalidChecksum:
            return "The release checksum is invalid."
        case .checksumMismatch:
            return "The downloaded release failed checksum verification."
        case .assetSize:
            return "The release asset is empty or exceeds its size limit."
        case .invalidArchive:
            return "The release archive is invalid or exceeds its extraction limits."
        case .invalidApplicationBundle:
            return "The downloaded application bundle is invalid."
        case .validationFailed(let detail):
            return detail.map { "Release validation failed: \($0)" } ?? "Release validation failed."
        }
    }
}
