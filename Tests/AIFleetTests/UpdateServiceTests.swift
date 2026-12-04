import CryptoKit
import XCTest
@testable import AIFleet

final class UpdateServiceTests: XCTestCase {
    func testUpdateHTTPFailureKeepsTheActualStageAndStatusCode() throws {
        let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://github.com/RoTorEx/ai-fleet/releases/latest")!,
            statusCode: 403, httpVersion: nil, headerFields: nil))
        XCTAssertThrowsError(try ReleaseUpdater.validate(response, operation: "Update check")) { error in
            XCTAssertTrue(error.localizedDescription.contains("Update check"))
            XCTAssertTrue(error.localizedDescription.contains("403"))
            XCTAssertFalse(error.localizedDescription.lowercased().contains("download"))
        }
    }

    func testPublicLatestReleaseRedirectAvoidsGitHubAPIAndValidatesDestination() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); UpdateURLProtocol.destination = nil }
        UpdateURLProtocol.destination = "https://github.com/RoTorEx/ai-fleet/releases/tag/v1.3.4"
        let release = try await ReleaseUpdater.latestRelease(session: session)
        XCTAssertEqual(release.version, "1.3.4")
        XCTAssertEqual(release.checksum.name, release.archive.name + ".sha256")
        XCTAssertTrue(release.archive.browserDownloadURL.path.contains("/releases/download/v1.3.4/"))
        for destination in ["https://github.com/another/repo/releases/tag/v1.3.4",
                            "https://example.test/RoTorEx/ai-fleet/releases/tag/v1.3.4",
                            "https://github.com/RoTorEx/ai-fleet/releases/tag/not-a-version"] {
            UpdateURLProtocol.destination = destination
            do {
                _ = try await ReleaseUpdater.latestRelease(session: session)
                XCTFail("Untrusted or malformed release destination must be rejected")
            } catch { }
        }
    }
    func testFutureUpdatesRequireAppleSilicon() throws {
        XCTAssertNoThrow(try ReleaseUpdater.requireSupportedArchitecture("aarch64"))
        XCTAssertThrowsError(try ReleaseUpdater.requireSupportedArchitecture("x86_64"))
        XCTAssertThrowsError(try ReleaseUpdater.requireSupportedArchitecture("unsupported"))
    }

    func testArchiveBudgetAndAssetOrigin() {
        let original = URL(string: "https://github.com/RoTorEx/ai-fleet/releases/download/v2.0.9/AIFleet-v2.0.9-macos-aarch64.zip")!
        XCTAssertTrue(ReleaseUpdater.isAssetURL(original, original: original))
        XCTAssertTrue(ReleaseUpdater.isAssetURL(URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset")!,
                                               original: original))
        XCTAssertFalse(ReleaseUpdater.isAssetURL(URL(string: "https://example.test/asset.zip")!, original: original))
        XCTAssertTrue(ReleaseUpdater.archiveFits("12 files, 7969120 bytes uncompressed, 2048 bytes compressed: 98.0%"))
        XCTAssertFalse(ReleaseUpdater.archiveFits("4097 files, 10 bytes uncompressed, 1 bytes compressed: 90.0%"))
        XCTAssertFalse(ReleaseUpdater.archiveFits("1 file, 201326593 bytes uncompressed, 10 bytes compressed: 99.0%"))
    }

    func testPrepareVerifiesAndExtractsAStandardReleaseArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = root.appendingPathComponent("source/AIFleet.app", isDirectory: true)
        let macOS = source.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: macOS.appendingPathComponent("AIFleet"))
        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "dev.ai-fleet", "CFBundleShortVersionString": "2.3.4",
            "CFBundleExecutable": "AIFleet", "CFBundlePackageType": "APPL"
        ], format: .xml, options: 0)
        try info.write(to: source.appendingPathComponent("Contents/Info.plist"))
        let sign = try XCTUnwrap(LocalCommandReader.readWithError(executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["--force", "--sign", "-", source.path]))
        XCTAssertEqual(sign.exitCode, 0, String(decoding: sign.error, as: UTF8.self))
        let zip = root.appendingPathComponent("release.zip")
        let pack = try XCTUnwrap(LocalCommandReader.readWithError(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, zip.path]))
        XCTAssertEqual(pack.exitCode, 0, String(decoding: pack.error, as: UTF8.self))
        let digest = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        let checksum = root.appendingPathComponent("release.zip.sha256")
        try "\(digest)  release.zip\n".write(to: checksum, atomically: true, encoding: .utf8)
        let prepared = try ReleaseUpdater.prepare(.init(version: "2.3.4", workspaceURL: root, archiveURL: zip, checksumURL: checksum))
        XCTAssertEqual(prepared.lastPathComponent, "AIFleet.app")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: prepared.appendingPathComponent("Contents/MacOS/AIFleet").path))
    }

    func testSemanticVersionOrdering() throws {
        XCTAssertLessThan(
            try XCTUnwrap(AppSemanticVersion("1.9.9")),
            try XCTUnwrap(AppSemanticVersion("2.0.0"))
        )
        XCTAssertLessThan(
            try XCTUnwrap(AppSemanticVersion("2.0.0")),
            try XCTUnwrap(AppSemanticVersion("2.1.0"))
        )
        XCTAssertLessThan(
            try XCTUnwrap(AppSemanticVersion("2.1.0")),
            try XCTUnwrap(AppSemanticVersion("2.1.1"))
        )
    }

    func testSemanticVersionRejectsUnsupportedFormats() {
        XCTAssertNil(AppSemanticVersion("v1.2.3"))
        XCTAssertNil(AppSemanticVersion("1.2"))
        XCTAssertNil(AppSemanticVersion("1.2.3-beta.1"))
        XCTAssertNil(AppSemanticVersion("01.2.3"))
        XCTAssertNil(AppSemanticVersion("1.-2.3"))
    }
}

private final class UpdateURLProtocol: URLProtocol {
    static var destination: String?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.url?.absoluteString, "https://github.com/RoTorEx/ai-fleet/releases/latest")
        XCTAssertEqual(request.httpMethod, "HEAD")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let response = HTTPURLResponse(url: URL(string: Self.destination!)!, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
