import XCTest
@testable import AIFleet

/// Saving a renewed Claude login through a fake `security` command. The real Keychain is never used.
final class KeychainSaveTests: XCTestCase {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("profile"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func shell(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    private func threadCount() -> Int {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)),
                      vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
        return Int(count)
    }

    // MARK: The process runner

    func testAProcessThatEndsIsReportedAtOnceWithItsStatus() {
        let started = Date()
        XCTAssertEqual(BoundedProcess.run(shell("cat >/dev/null"), input: Data("line\n".utf8), timeout: 10), .exited(0))
        XCTAssertEqual(BoundedProcess.run(shell("exit 7"), timeout: 10), .exited(7))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let missing = Process()
        missing.executableURL = URL(fileURLWithPath: "/nonexistent/command")
        XCTAssertEqual(BoundedProcess.run(missing, timeout: 1), .notStarted)
    }

    func testAnExitBeforeTheWaitingStartsIsNotMissed() {
        // The child exits at once and never reads; the input is larger than a pipe holds.
        let input = Data(repeating: 0x61, count: 200_000)
        let started = Date()
        for _ in 0..<30 {
            XCTAssertEqual(BoundedProcess.run(shell("exit 0"), input: input, timeout: 10), .exited(0))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    func testAProcessThatHangsIsStoppedAndIsGoneOnReturn() {
        // It neither reads its input nor ends.
        let process = shell("exec sleep 30")
        let started = Date()
        XCTAssertEqual(BoundedProcess.run(process, input: Data(repeating: 0x61, count: 200_000), timeout: 0.3), .stopped)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        XCTAssertFalse(process.isRunning)
    }

    func testStoppedProcessesWithUnreadInputLeaveNoThreadsBehind() {
        for _ in 0..<3 { _ = BoundedProcess.run(shell("exec sleep 30"), input: Data(repeating: 0x61, count: 200_000), timeout: 0.1) }
        let before = threadCount()
        // Each of these still has input that nobody read when it is stopped.
        var kept: [Process] = []
        for _ in 0..<12 {
            let process = shell("exec sleep 30")
            kept.append(process)
            XCTAssertEqual(BoundedProcess.run(process, input: Data(repeating: 0x61, count: 200_000), timeout: 0.1), .stopped)
        }
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertLessThanOrEqual(threadCount(), before + 4, "a stopped process must not leave its writer waiting")
        XCTAssertEqual(kept.filter(\.isRunning).count, 0)
    }

    // MARK: A stand-in for /usr/bin/security

    /// Keeps one item in a file next to itself. `mode` decides how the next write behaves:
    /// `quick`, `refuse` (fails without saving), `late` (saves, then lingers), `hang` (never saves or ends).
    private func fakeSecurity(in root: URL, item: Data) throws -> ClaudeTokenRefresh.Store {
        let command = root.appendingPathComponent("security")
        let script = """
        #!/bin/sh
        dir=$(dirname "$0")
        mode=$(cat "$dir/mode" 2>/dev/null || echo quick)
        case "$1" in
        find-generic-password)
            [ -f "$dir/item" ] || exit 44
            cat "$dir/item"; echo
            ;;
        -i)
            echo write >> "$dir/writes"
            [ "$mode" = hang ] && exec sleep 30
            [ "$mode" = refuse ] && exit 1
            IFS= read -r line
            hex=${line##*-X \\"}
            hex=${hex%\\"}
            printf '%s' "$hex" | xxd -r -p > "$dir/item.new" && mv "$dir/item.new" "$dir/item"
            [ "$mode" = late ] && exec sleep 30
            exit 0
            ;;
        esac
        """
        try script.write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        try item.write(to: root.appendingPathComponent("item"))
        return ClaudeTokenRefresh.Store(directory: root.appendingPathComponent("profile"), keychainService: "fake-service",
                                        security: command, writeTimeout: 1.5)
    }

    private func setMode(_ mode: String, in root: URL) {
        try? Data(mode.utf8).write(to: root.appendingPathComponent("mode"))
    }

    private func writes(in root: URL) -> Int {
        (try? String(contentsOf: root.appendingPathComponent("writes"), encoding: .utf8))?.split(separator: "\n").count ?? 0
    }

    /// An invented login whose access part has expired. None of these strings is a real token.
    private var expired: Data {
        Data(#"{"claudeAiOauth":{"accessToken":"old-access","expiresAt":1000,"refreshToken":"old-refresh","scopes":["user:inference"],"subscriptionType":"pro"}}"#.utf8)
    }

    private func renew(_ store: ClaudeTokenRefresh.Store, beforeReply: @escaping @Sendable () -> Void = {}) async throws
        -> (outcome: ClaudeTokenRefresh.Outcome, exchanges: Int) {
        let suite = TestDefaults.suite("keychain-save")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let calls = Counter()
        let outcome = await ClaudeTokenRefresh.perform(store, defaults: defaults, now: Date()) { request in
            await calls.add()
            beforeReply()
            let reply = Data(#"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":28800}"#.utf8)
            return (reply, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        return (outcome, await calls.count)
    }

    private actor Counter {
        var count = 0
        func add() { count += 1 }
    }

    private func savedRefreshToken(_ store: ClaudeTokenRefresh.Store) -> String? {
        ClaudeTokenRefresh.read(store).flatMap(ClaudeTokenRefresh.oauthObject)?["refreshToken"] as? String
    }

    // MARK: Renewal saved through the command

    func testAQuickSaveIsARenewal() async throws {
        let root = try root()
        let store = try fakeSecurity(in: root, item: expired)
        let result = try await renew(store)
        XCTAssertEqual(result.outcome, .refreshed)
        XCTAssertEqual(result.exchanges, 1)
        XCTAssertEqual(savedRefreshToken(store), "new-refresh")
        XCTAssertEqual(writes(in: root), 2, "the trial write and the save")
    }

    func testASaveThatSucceededButWasReportedLateIsStillARenewal() async throws {
        let root = try root()
        let store = try fakeSecurity(in: root, item: expired)
        // The command saves the renewed login and then does not end in time.
        let result = try await renew(store) { [self] in setMode("late", in: root) }
        XCTAssertEqual(result.outcome, .refreshed, "the item holds the new login, so the renewal was saved")
        XCTAssertEqual(savedRefreshToken(store), "new-refresh")
    }

    func testASaveThatReallyHangsIsStoppedAndReportedAsFailed() async throws {
        let root = try root()
        let store = try fakeSecurity(in: root, item: expired)
        let started = Date()
        let result = try await renew(store) { [self] in setMode("hang", in: root) }
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(savedRefreshToken(store), "old-refresh", "nothing was saved")
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        XCTAssertEqual(ClaudeTokenRefresh.write(expired, to: store), .unknown, "a stopped write does not claim either result")
    }

    func testNoTokenIsSpentWhenTheTrialWriteHangsOrIsRefused() async throws {
        for mode in ["hang", "refuse"] {
            let root = try root()
            let store = try fakeSecurity(in: root, item: expired)
            setMode(mode, in: root)
            let result = try await renew(store)
            XCTAssertEqual(result.outcome, .failed, mode)
            XCTAssertEqual(result.exchanges, 0, "\(mode): the refresh token must not be sent")
            XCTAssertEqual(savedRefreshToken(store), "old-refresh", mode)
        }
    }

    func testManySavesInARowLeaveNoThreadsBehind() throws {
        let root = try root()
        let store = try fakeSecurity(in: root, item: expired)
        // Warm up, so that threads the system starts once do not count.
        for _ in 0..<5 { XCTAssertEqual(ClaudeTokenRefresh.write(expired, to: store), .saved) }
        let before = threadCount()
        for _ in 0..<60 { XCTAssertEqual(ClaudeTokenRefresh.write(expired, to: store), .saved) }
        // Stopped writes must not leave anything behind either.
        setMode("hang", in: root)
        for _ in 0..<4 { XCTAssertEqual(ClaudeTokenRefresh.write(expired, to: store), .unknown) }
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertLessThanOrEqual(threadCount(), before + 6, "69 writes must not add a thread each")
        XCTAssertEqual(ClaudeTokenRefresh.read(store), expired)
    }
}
