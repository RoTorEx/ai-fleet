import XCTest
@testable import AIFleet

final class QuotaRecoveryRegressionTests: XCTestCase {
    func testAuthOutputLargerThanPipeIsDrainedBeforeExit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let command = root.appendingPathComponent("auth")
        let script = """
        #!/bin/sh
        /usr/bin/head -c 1048576 /dev/zero
        /usr/bin/head -c 1048576 /dev/zero >&2
        """
        try script.write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let result = try XCTUnwrap(LocalCommandReader.readWithError(executableURL: command, arguments: [], timeout: 3))
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.data.count, 1048576)
        XCTAssertEqual(result.error.count, 65_536)
    }

    func testNativeCommandRejectsOutputAboveItsBudget() throws {
        let result = LocalCommandReader.read(executableURL: URL(fileURLWithPath: "/usr/bin/head"),
                                             arguments: ["-c", String(2 * 1_048_576 + 1), "/dev/zero"],
                                             timeout: 3)
        XCTAssertNil(result)
    }

    func testProviderFileReadsOnlyBoundedRegularFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: file)
        XCTAssertEqual(ProviderFile.text(file, limit: 2), "{}")
        XCTAssertNil(ProviderFile.read(file, limit: 1))
        XCTAssertNil(ProviderFile.read(directory))
    }

    func testQuotaTransportRejectsOversizedResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuotaBodyFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://quota.example.test/usage")!)
        do {
            _ = try await session.quotaData(for: request)
            XCTFail("Expected the response's declared size to be rejected")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }
    }

    func testClaudeMissingReportedDirectoryUsesExactRequestedProfile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"claudeAiOauth":{"accessToken":"fixture-profile-token","scopes":["user:profile"]}}"#.utf8)
            .write(to: root.appendingPathComponent(".credentials.json"))
        let profile = ClaudeProfile(id: "fixture", name: "Fixture", configDirectory: root.path)
        let snapshot = ClaudeAuthSnapshot(auth: .signedIn, authMethod: "claude.ai")
        XCTAssertEqual(ClaudeQuotaCredential.resolve(snapshot: snapshot, profile: profile).credential?.accessToken, "fixture-profile-token")
    }

    func testOwnedAppServerIgnoringTerminateCannotBlockQuotaRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let command = root.appendingPathComponent("app-server")
        try "#!/bin/sh\ntrap '' TERM\nwhile :; do :; done\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let start = Date()
        XCTAssertThrowsError(try CodexAccountUsageReader(executableURL: command, timeout: 0.2).refreshAuthentication()) {
            XCTAssertEqual($0 as? CodexAccountUsageReaderError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    }

    func testUnrepresentableQuotaCountsAreUnavailableRatherThanCrashing() throws {
        let value = try JSONDecoder().decode(KimiCodeUsageResponse.self,
            from: Data(#"{"usage":{"limit":1e100,"used":3,"remaining":1e100}}"#.utf8))
        XCTAssertNil(value.usage?.limit)
        XCTAssertNil(value.usage?.remaining)
        XCTAssertEqual(value.usage?.used, 3)
    }
}

private final class QuotaBodyFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Data(count: 1_048_577)
        let reply = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Length": String(body.count)])!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
