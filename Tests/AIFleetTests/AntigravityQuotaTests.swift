import XCTest
@testable import AIFleet

final class AntigravityQuotaTests: XCTestCase {
    func testSignInUsesTheCLIsACPBrowserAuthentication() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("agy")
        let script = #"""
        #!/bin/sh
        set -eu
        test "$#" -eq 1 && test "$1" = acp
        IFS= read -r initialization
        case "$initialization" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"}]}}'
        IFS= read -r login
        case "$login" in *'"method":"authenticate"'*) ;; *) exit 2 ;; esac
        case "$login" in *'"methodId":"oauth-personal"'*) ;; *) exit 3 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","method":"test/notification"}' '{"jsonrpc":"2.0","id":2,"result":{}}'
        """# + "\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        try AntigravityAuthentication().run(executable: executable, timeout: 3)
    }

    private func stored(_ json: String) -> Data {
        Data(("go-keyring-base64:" + Data(json.utf8).base64EncodedString() + "\n").utf8)
    }

    func testKeychainRecordNeedsAnUnexpiredAccessTokenAndARefreshTokenAloneProvesNothing() {
        // The record shape Antigravity CLI 1.5.15 stores; Go writes the expiry with nanoseconds.
        let now = AntigravityLoginSnapshot.date("2026-11-23T13:30:00+01:00")!
        let record = { (expiry: String) in
            #"{"token":{"access_token":"fixture-access","token_type":"Bearer","refresh_token":"fixture-refresh","expiry":"\#(expiry)","expires_in":3599},"auth_method":"consumer","id_token_email":"person@example.test"}"#
        }
        let live = AntigravityLoginSnapshot.decode(stored(record("2026-11-23T14:09:57.123456789+01:00")), now: now)
        XCTAssertEqual(live.auth, .signedIn)
        XCTAssertEqual(live.accessToken, "fixture-access")
        XCTAssertEqual(live.email, "person@example.test")
        let expired = AntigravityLoginSnapshot.decode(stored(record("2026-11-23T12:09:57.5+01:00")), now: now)
        XCTAssertEqual(expired.auth, .unknown, "Only the CLI renews the token")
        XCTAssertTrue(expired.expired)
        XCTAssertNil(expired.accessToken)
        XCTAssertEqual(AntigravityLoginSnapshot.decode(stored(#"{"token":{}}"#), now: now).auth, .signedOut)
        XCTAssertEqual(AntigravityLoginSnapshot.decode(Data("go-keyring-base64:%%%".utf8), now: now).auth, .unknown)
        XCTAssertEqual(AntigravityLoginSnapshot.decode(Data("broken".utf8), now: now).auth, .unknown)
        XCTAssertEqual(AntigravityLoginSnapshot.decode(Data(record("2026-11-23T14:09:57Z").utf8), now: now).auth, .signedIn,
                       "A plain JSON record is read too")
    }

    func testExpiredSignInSaysHowToRenewAndCannotCountAsSignedIn() async {
        let expired = await AntigravityQuota.check(read: { AntigravityLoginSnapshot(auth: .unknown, email: "person@example.test", expired: true) })
        XCTAssertEqual(expired.detail, "Open agy to renew sign-in")
        XCTAssertEqual(expired.authentication, .unknown)
        XCTAssertFalse(expired.hasCurrentQuota)
        let signedOut = await AntigravityQuota.check(read: { AntigravityLoginSnapshot(auth: .signedOut) })
        XCTAssertEqual(signedOut.detail, "Sign in required")
        XCTAssertEqual(signedOut.authentication, .signInRequired)
    }

    func testModelQuotaJoinsThinkingLevelsKeepsZeroAndSkipsModelsWithoutAMeasurement() throws {
        let json = #"""
        {"models":{
          "gemini-3.8-flash-high":{"displayName":"Gemini 3.8 Flash (High)","quotaInfo":{"remainingFraction":0.8,"resetTime":"2026-11-23T18:00:00Z"}},
          "gemini-3.8-flash-low":{"displayName":"Gemini 3.8 Flash (Low)","quotaInfo":{"remainingFraction":0.8,"resetTime":"2026-11-23T18:00:00Z"}},
          "claude-opus-4-6-thinking":{"displayName":"Claude Opus 4.6 (Thinking)","quotaInfo":{"resetTime":"2026-11-24T09:00:00Z"}},
          "claude-sonnet-4-6":{"displayName":"Claude Sonnet 4.6 (Thinking)","quotaInfo":{"remainingFraction":0.35}},
          "gpt-oss-120b-medium":{"displayName":"GPT-OSS 120B (Medium)","quotaInfo":{}},
          "retired":{"displayName":"Retired","disabled":true,"quotaInfo":{"remainingFraction":0.01}},
          "tab-model":{"displayName":"Tab"},
          "broken":{"quotaInfo":{"remainingFraction":7}}
        },"defaultAgentModelId":"gemini-3.8-flash-high"}
        """#
        let status = try AntigravityQuota.decode(Data(json.utf8), account: nil)
        XCTAssertEqual(status.limitWindows.map(\.label),
                       ["Claude Opus 4.6 (Thinking)", "Claude Sonnet 4.6 (Thinking)", "Gemini 3.8 Flash"])
        XCTAssertEqual(status.limitWindows.map(\.remainingPercent), [0, 35, 80],
                       "A quota with a reset time and no fraction is spent: proto3 JSON leaves out a zero")
        XCTAssertEqual(status.remainingPercent, 0)
        XCTAssertFalse(status.isAccountQuotaExhausted, "Older CLIs report independent quotas per model")
        XCTAssertEqual(status.windowLabel, "Claude Opus 4.6 (Thinking)")
        XCTAssertEqual(status.state, .limited)
        XCTAssertNotNil(status.limitWindows[2].resetAt)
        XCTAssertNil(status.limitWindows[1].resetAt)
        // Levels of one model that disagree stay separate lines.
        let split = #"{"models":{"a-high":{"displayName":"A (High)","quotaInfo":{"remainingFraction":0.5}},"a-low":{"displayName":"A (Low)","quotaInfo":{"remainingFraction":0.9}}}}"#
        XCTAssertEqual(try AntigravityQuota.decode(Data(split.utf8), account: nil).limitWindows.map(\.label), ["A (High)", "A (Low)"])
        let empty = try AntigravityQuota.decode(Data(#"{"models":{}}"#.utf8), account: nil)
        XCTAssertEqual(empty.detail, "Signed in · no quota data")
        XCTAssertNil(empty.remainingPercent)
    }

    func testQuotaRequestVerifiesEmailReadsPlanAndListsModelsWithoutGeneration() async {
        let session = mockSession()
        AntigravityProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            switch (request.url!.host, request.url!.path) {
            case ("www.googleapis.com", "/oauth2/v2/userinfo"): return (200, #"{"email":"actual@example.test"}"#)
            case ("daily-cloudcode-pa.googleapis.com", "/v1internal:loadCodeAssist"):
                return (200, #"{"cloudaicompanionProject":{"id":"test-project"},"currentTier":{"name":"Antigravity Starter Quota"}}"#)
            case ("daily-cloudcode-pa.googleapis.com", "/v1internal:fetchAvailableModels"):
                let body = request.httpBody ?? request.httpBodyStream.map(Self.readStream)
                XCTAssertEqual(body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] }, ["project": "test-project"])
                return (200, #"{"models":{"m":{"displayName":"Model","quotaInfo":{"remainingFraction":0.6}}}}"#)
            default: XCTFail("Unexpected endpoint \(request.url!)"); return (500, "{}")
            }
        }
        defer { AntigravityProtocol.handler = nil }
        let result = await AntigravityQuota.fetch(token: "fixture", cachedEmail: "stored@example.test", session: session).status
        XCTAssertEqual(result.id, "antigravity")
        XCTAssertEqual(result.remainingPercent, 60)
        XCTAssertEqual(result.account?.email, "actual@example.test")
        XCTAssertEqual(result.account?.planLabel, "Antigravity Starter Quota")
        XCTAssertTrue(result.hasCurrentQuota)
    }

    func testPlanLookupFailureStillListsModelsAndRejectedTokenRequiresSignIn() async {
        let session = mockSession()
        AntigravityProtocol.handler = { request in
            switch request.url!.path {
            case "/oauth2/v2/userinfo": return (200, #"{"email":"actual@example.test"}"#)
            case "/v1internal:loadCodeAssist": return (400, "{}")
            case "/v1internal:fetchAvailableModels":
                let body = request.httpBody ?? request.httpBodyStream.map(Self.readStream)
                XCTAssertEqual(body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] }, [:])
                return (200, #"{"models":{"m":{"quotaInfo":{"remainingFraction":1}}}}"#)
            default: return (500, "{}")
            }
        }
        let listed = await AntigravityQuota.fetch(token: "fixture", session: session).status
        XCTAssertEqual(listed.remainingPercent, 100)
        XCTAssertEqual(listed.windowLabel, "m")
        AntigravityProtocol.handler = { request in
            request.url!.path == "/oauth2/v2/userinfo" ? (200, #"{"email":"actual@example.test"}"#) : (401, "{}")
        }
        defer { AntigravityProtocol.handler = nil }
        let rejected = await AntigravityQuota.fetch(token: "fixture", session: session).status
        XCTAssertEqual(rejected.authentication, .signInRequired)
        XCTAssertNil(rejected.remainingPercent, "A failure never becomes a full quota")
    }

    func testAntigravityHasItsOwnNativeLoginAndProcessIdentity() {
        XCTAssertEqual(ProviderCatalog.definition(for: "antigravity")?.name, "Antigravity")
        XCTAssertEqual(CodexProcessControl.provider(executable: "/opt/homebrew/Caskroom/antigravity-cli/1.5.15/antigravity", script: nil),
                       "antigravity")
        XCTAssertThrowsError(try ProviderLogout().signOut("antigravity"))
    }

    @MainActor
    func testNativeTerminalLaunchKeepsTheAntigravityExecutableAndLoginScope() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let executable = bin.appendingPathComponent("agy")
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let profile = ProviderLaunchProfile(providerID: "antigravity", accountID: "default", email: "agent@example.test", native: true)
        let plan = try ProviderTerminalLaunch.plan("antigravity", arguments: [], home: home,
            environment: ["PATH": bin.path, "AGY_ADC_AUTH": "true", "GEMINI_API_KEY": "fixture"], explicitProfile: profile)
        XCTAssertTrue(AccountTerminalLaunch.supports("antigravity"))
        XCTAssertEqual(plan.executable, executable)
        XCTAssertEqual(plan.directory, home.appendingPathComponent(".gemini/antigravity-cli"))
        XCTAssertEqual(plan.arguments, [])
        XCTAssertEqual(plan.environment, ["PATH": bin.path])
        XCTAssertEqual(try AccountTerminalLaunch.nativeArguments(for: "antigravity", action: [AccountTerminalLaunch.signOutOption]),
                       ["--prompt-interactive", "/logout"])
        XCTAssertThrowsError(try AccountTerminalLaunch.nativeArguments(for: "gemini", action: [AccountTerminalLaunch.signOutOption]))
    }

    @MainActor
    func testSwitchMovesEachAccountLoginIntoTheNativeLoginAndKeepsBothProfiles() throws {
        let suite = TestDefaults.suite("antigravity-launch")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let home = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let executable = try fixtureExecutable(in: home)
        let connection = ProviderConnection.global("antigravity")
        let accounts = ["first@example.test", "second@example.test"].enumerated().map { index, email in
            FleetAccount(id: UUID().uuidString, badgeIndex: index, name: email, email: email, connections: [connection])
        }
        let profiles = accounts.map {
            ProviderLaunchProfile(providerID: "antigravity", accountID: $0.id, email: $0.email,
                                  native: false, credentialHomeID: UUID().uuidString)
        }
        for (account, profile) in zip(accounts, profiles) {
            try ProviderTerminalLaunch.prepare(profile, home: home)
            let login = #"{"token":{"access_token":"a","refresh_token":"r-\#(account.email)"},"id_token_email":"\#(account.email)"}"#
            try AntigravityNativeLogin.save(Data(login.utf8), to: ProviderTerminalLaunch.directory(profile, home: home))
        }
        defaults.set(try JSONEncoder().encode(profiles), forKey: ProviderTerminalLaunch.defaultsKey)
        let store = ProviderLaunchStore(defaults: defaults, home: home)
        let environment = ["PATH": home.path, "GEMINI_API_KEY": "fixture"]
        var directories: [URL] = []
        for (account, profile) in zip(accounts, profiles) {
            let identity = ProviderAccountIdentity(email: account.email, organizationID: nil, organizationName: nil, subscriptionType: nil)
            let observed = ProviderStatus(id: "antigravity", name: "Antigravity", state: .ok, detail: "Fixture",
                                          lastUpdated: .now, account: identity, authentication: .signedIn)
            store.switchAccount(account, providerID: "antigravity", global: observed, observed: observed, accounts: accounts,
                                environment: environment, confirmTerminalSetup: { XCTFail("Fleet uses its own launch action"); return false })
            XCTAssertFalse(store.messageIsError, store.message ?? "")
            XCTAssertEqual(store.selected["antigravity"], account.id)
            // Plain agy now reads this account's login.
            XCTAssertEqual(try store.antigravityKeychain.read().flatMap(AntigravityNativeLogin.email), account.email)
            let plan = try ProviderTerminalLaunch.plan("antigravity", arguments: [], home: home,
                environment: environment, explicitProfile: try store.terminalProfile(for: account, providerID: "antigravity"))
            let directory = try XCTUnwrap(plan.directory)
            XCTAssertEqual(plan.executable, executable)
            XCTAssertEqual(plan.environment, ["PATH": home.path, AntigravityProfile.fileStorageKey: "1"])
            XCTAssertEqual(plan.arguments, ["--gemini_dir", directory.deletingLastPathComponent().path, "--app_data_dir", "antigravity-cli"])
            XCTAssertEqual(directory, try ProviderTerminalLaunch.directory(profile, home: home))
            directories.append(directory)
        }
        XCTAssertEqual(Set(directories).count, 2)
        let restored = ProviderLaunchStore(defaults: defaults, home: home)
        XCTAssertEqual(restored.selected["antigravity"], accounts.last?.id)
        XCTAssertEqual(restored.profiles, profiles)
        XCTAssertTrue(ShellLaunchEnvironment.values(home: home).isEmpty)
        let ordinary = try ProviderTerminalLaunch.plan("antigravity", arguments: [], home: home, environment: environment)
        XCTAssertEqual(ordinary.environment, environment)
        XCTAssertTrue(ordinary.arguments.isEmpty)
        try restored.forgetProvider("antigravity", accountID: accounts[1].id)
        XCTAssertNil(restored.selected["antigravity"])
        XCTAssertEqual(restored.profiles, [profiles[0]])
    }

    func testFileBackedProfilesAuthenticateMeasureResetsAndSignOutIndependently() async throws {
        let home = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let executable = try fixtureExecutable(in: home)
        let names = ["first", "second"]
        let directories = try names.map { name -> URL in
            let profile = ProviderLaunchProfile(providerID: "antigravity", accountID: UUID().uuidString, email: "\(name)@example.test",
                                                native: false, credentialHomeID: UUID().uuidString)
            try ProviderTerminalLaunch.prepare(profile, home: home)
            let directory = try ProviderTerminalLaunch.directory(profile, home: home)
            try name.write(to: directory.appendingPathComponent("fixture-account"), atomically: true, encoding: .utf8)
            try AntigravityAuthentication().run(executable: executable, directory: directory, timeout: 3)
            return directory
        }
        let reset = "2026-12-09T09:00:00Z"
        let session = mockSession()
        AntigravityProtocol.handler = { request in
            if request.url?.path == "/oauth2/v2/userinfo",
               let name = request.value(forHTTPHeaderField: "Authorization")?.components(separatedBy: " ").last,
               names.contains(name) { return (200, #"{"email":"\#(name)@example.test"}"#) }
            return (403, "{}")
        }
        defer { AntigravityProtocol.handler = nil }
        let poller = QuotaRequestPoller(defaults: nil, provider: ProviderCatalog.antigravity)
        for (index, directory) in directories.enumerated() {
            let status = await AntigravityQuota.check(directory: directory, poller: poller, session: session, executable: executable)
            XCTAssertEqual(status.authentication, .signedIn)
            XCTAssertEqual(status.account?.email, "\(names[index])@example.test")
            XCTAssertEqual(status.limitWindows.first?.remainingPercent, index == 0 ? 80 : 20)
            XCTAssertEqual(status.limitWindows.first?.resetAt, AntigravityLoginSnapshot.date(reset))
            XCTAssertNil(status.resetCredits)
        }
        let native = home.appendingPathComponent(".gemini/antigravity-cli")
        try FileManager.default.createDirectory(at: native, withIntermediateDirectories: true)
        let token = native.appendingPathComponent(AntigravityProfile.tokenFile)
        try "native fixture".write(to: token, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AntigravityProfile.clearLogin(directory: native, home: home))
        let sessionMarker = try CodexTerminalLaunch.registerSession(directory: directories[1])
        XCTAssertThrowsError(try AntigravityProfile.clearLogin(directory: directories[1], home: home))
        try FileManager.default.removeItem(at: sessionMarker)
        try AntigravityProfile.clearLogin(directory: directories[1], home: home)
        let signedOut = await AntigravityQuota.check(directory: directories[1], poller: poller, session: session, executable: executable)
        XCTAssertEqual(signedOut.authentication, .signInRequired)
        XCTAssertTrue(signedOut.limitWindows.isEmpty)
        XCTAssertEqual(AntigravityLoginSnapshot.read(directory: directories[0]).email, "first@example.test")
        XCTAssertEqual(try String(contentsOf: token, encoding: .utf8), "native fixture")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directories[1].appendingPathComponent("fixture-account").path))
    }

    private func scratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Fleet Profiles \(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func fixtureExecutable(in home: URL) throws -> URL {
        let executable = home.appendingPathComponent("agy")
        let script = #"""
        #!/bin/sh
        set -eu
        [ "$AGY_CLI_FORCE_FILE_TOKEN_STORAGE" = 1 ]
        [ -z "${GEMINI_API_KEY:-}" ]
        if [ "$1" = acp ]; then
            [ "$2" = --gemini-dir ] && [ "$4" = --app-data-dir ]
            folder="$3/$5"
            IFS= read -r request
            printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"}]}}'
            IFS= read -r request
            case "$request" in *'"methodId":"oauth-personal"'*) ;; *) exit 2 ;; esac
            name="$(cat "$folder/fixture-account")"
            umask 077
            printf '{"token":{"access_token":"%s","expiry":"2099-12-03T08:00:00Z"},"id_token_email":"%s@example.test"}\n' "$name" "$name" > "$folder/antigravity-oauth-token"
            printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{}}'
            exit 0
        fi
        [ "$1" = --gemini_dir ] && [ "$3" = --app_data_dir ] && [ "$5" = --log-file ]
        [ "$7" = usage ] && [ "$8" = --json ]
        folder="$2/$4"
        printf 'fixture appDataDir=%s scope\nUsing file-based token storage because AGY_CLI_FORCE_FILE_TOKEN_STORAGE is set\n' "$folder" > "$6"
        [ -f "$folder/antigravity-oauth-token" ] || exit 1
        case "$(cat "$folder/fixture-account")" in first) remaining=0.8 ;; second) remaining=0.2 ;; *) exit 3 ;; esac
        printf '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"Gemini-weekly","window":"weekly","remaining_fraction":%s,"reset_time":"2026-12-09T09:00:00Z"}]}]}}}\n' "$remaining"
        """# + "\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable
    }

    private let nativeUsage = #"""
    {"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Orchestrator (Neon)","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2026-12-09T09:00:00Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.84},
        {"id":"invalid","window":"5h","remaining_fraction":1.2},
        {"id":"unknown","window":"weekly"},
        {"disabled":true},{"id":"hidden","window":"5h","remaining_fraction":0,"disabled":true}]},
      {"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[
        {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
        {"id":"3p-5h","window":"5h","remaining_fraction":0.62}]}]}}}
    """#

    func testNativeQuotaThroughCheckShowsProviderReportedGroupsWhenPlanEndpointDeniesAccess() async throws {
        let report = Data(nativeUsage.utf8)
        let login = AntigravityLoginSnapshot(auth: .signedIn, accessToken: "fixture", email: "person@example.test", credentialKey: "test-key")
        AntigravityProtocol.handler = { request in
            switch request.url!.path {
            case "/oauth2/v2/userinfo": return (200, #"{"email":"person@example.test"}"#)
            case "/v1internal:loadCodeAssist": return (403, "{}")
            default: XCTFail("The grouped report supplies quota without another endpoint"); return (500, "{}")
            }
        }
        defer { AntigravityProtocol.handler = nil }
        let poller = QuotaRequestPoller(defaults: nil, provider: ProviderCatalog.antigravity)
        let status = await AntigravityQuota.check(poller: poller, session: mockSession(), usage: { .report(report) }, read: { login })
        XCTAssertTrue(status.hasCurrentQuota)
        XCTAssertEqual(status.remainingPercent, 0)
        XCTAssertFalse(status.isAccountQuotaExhausted, "A spent Gemini week still leaves the Claude group available")
        let windows = status.limitWindows
        guard windows.count == 4 else { return XCTFail("Expected both windows for both groups") }
        XCTAssertEqual(windows.map(\.label), ["5h", "7d", "5h (Claude)", "7d (Claude)"])
        XCTAssertEqual(windows.map(\.remainingPercent), [84, 0, 62, 100])
        XCTAssertEqual(windows[1].resetAt, AntigravityLoginSnapshot.date("2026-12-09T09:00:00Z"))
        XCTAssertNil(windows[3].resetAt, "The CLI uses the Unix epoch for an unreported reset")
        XCTAssertEqual(status.blockingWindow(for: windows[0])?.id, "gemini-weekly")
        XCTAssertNil(status.blockingWindow(for: windows[2]), "A spent Gemini week must not hide another group's quota")
    }

    func testModelAccessFollowsMembershipAndOnlyBuiltInUsageReportsAreAccepted() throws {
        let reordered = nativeUsage.replacingOccurrences(of: "Gemini 4 Neon, Gemini 4 Carbon, Orchestrator (Neon)",
                                                        with: "Orchestrator (Neon), Gemini 4 Neon, GPT-5")
        XCTAssertEqual(try AntigravityUsage.windows(from: Data(reordered.utf8)).first?.label, "5h (Gemini, GPT)")
        let standalone = nativeUsage.replacingOccurrences(of: "Gemini 4 Neon, Gemini 4 Carbon, ", with: "")
        XCTAssertEqual(try AntigravityUsage.windows(from: Data(standalone.utf8)).first?.label, "5h (Orchestrator)")
        let withGPT = nativeUsage.replacingOccurrences(of: "Claude Sonnet 5.5", with: "Claude Sonnet 5.5, GPT-5, Claude Opus 5.6")
        XCTAssertEqual(try AntigravityUsage.windows(from: Data(withGPT.utf8)).last?.label, "7d (Claude, GPT)")
        for invalid in [nativeUsage.replacingOccurrences(of: #""num_turns":0"#, with: #""num_turns":1"#),
                        nativeUsage.replacingOccurrences(of: #""name":"usage""#, with: #""name":"model""#),
                        #"{"status":"SUCCESS","response":"100%"}"#] {
            XCTAssertThrowsError(try AntigravityUsage.windows(from: Data(invalid.utf8)))
        }
    }

    func testNativeUsageRequiresConfirmedAccountAndKeepsRateLimitCooldown() async {
        AntigravityProtocol.handler = { _ in (200, #"{"email":"actual@example.test"}"#) }
        defer { AntigravityProtocol.handler = nil }
        let session = mockSession()
        let mismatch = await AntigravityQuota.fetch(token: "fixture", cachedEmail: "other@example.test", session: session,
                                                    usage: .report(Data(nativeUsage.utf8)))
        XCTAssertEqual(mismatch.status.quotaFailure, .identityUnverified)
        XCTAssertFalse(mismatch.status.hasCurrentQuota)
        let unverified = await AntigravityQuota.fetch(token: "fixture", session: session, usage: .failed(.accountVerification))
        XCTAssertEqual(unverified.status.quotaFailure, .accountVerification)
        XCTAssertEqual(unverified.status.authentication, .signedIn)
        XCTAssertEqual(MenuConnectionState(status: unverified.status).detail, "Google account needs verification")
        let limited = await AntigravityQuota.fetch(token: "fixture", session: session, usage: .failed(.rateLimited))
        XCTAssertTrue(limited.rateLimited)
        XCTAssertEqual(limited.status.authentication, .signedIn)
        XCTAssertNil(limited.status.remainingPercent)
    }

    func testNativeCommandErrorsDoNotTreatDigitsInARequestIDAsSignOut() {
        let cases: [(String, String, Int32, ProviderStatus.QuotaFailure)] = [
            (#"{"status":"ERROR","error":{"code":429}}"#, "", 0, .rateLimited),
            ("", "HTTP 403 Forbidden", 1, .accessDenied),
            (#"{"status":"ERROR","conversation_id":"trace-401","error":"network unavailable"}"#, "", 1, .unavailable),
            ("", "Error: Eligibility check failed: Your current account is not eligible for Antigravity. Verify your account to continue.",
             1, .accountVerification)
        ]
        for (out, err, exit, expected) in cases {
            let result = AntigravityUsage.reading(stdout: Data(out.utf8), stderr: Data(err.utf8), exitCode: exit)
            guard case .failed(let reason) = result else { return XCTFail("Expected a CLI failure") }
            XCTAssertEqual(reason, expected)
        }
    }

    func testNativeCommandRunsWithTheLoginHomeAndSlashCommandsEnabled() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("agy")
        let script = #"""
        #!/bin/sh
        set -eu
        if [ "$1" = --version ]; then echo 1.5.20; exit 0; fi
        test -n "$HOME" && test -d "$HOME" || exit 1
        test "$#" -eq 6 && test "$1" = --settings && test "$2" = '{"disableSlashCommands":false}' || exit 2
        test "$3" = -p && test "$4" = /usage && test "$5" = --output-format && test "$6" = json || exit 3
        printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[]}}}'
        """# + "\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        guard case .report(let data) = AntigravityUsage.read(executable: executable) else {
            return XCTFail("The native quota command needs the login home")
        }
        XCTAssertTrue(try AntigravityUsage.windows(from: data).isEmpty)
    }

    func testLiveSignedInCLIProvidesGroupedQuotaThroughFleet() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FLEET_TEST_LIVE_ANTIGRAVITY"] == "1",
                          "Requires an explicitly selected local Antigravity login and CLI 1.5.20 or newer")
        let status = await AntigravityQuota.check(manualRequestID: UUID(),
            poller: .init(defaults: nil, provider: ProviderCatalog.antigravity))
        XCTAssertTrue(status.hasCurrentQuota, status.detail)
        XCTAssertFalse(status.account?.email?.isEmpty ?? true)
        XCTAssertFalse(status.limitWindows.isEmpty)
        XCTAssertTrue(status.limitWindows.allSatisfy { $0.quotaGroup != nil })
        XCTAssertNil(status.resetCredits, "Quota window reset dates do not supply a one-time reset balance")
        print("Antigravity supplied \(status.limitWindows.filter { $0.resetAt != nil }.count) reset dates across \(status.limitWindows.count) windows.")
        let home = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let executable = try XCTUnwrap(ProviderCatalog.executableURL(for: ProviderCatalog.antigravity))
        for name in ["Test Profile A", "Test Profile B"] {
            let directory = home.appendingPathComponent(name).appendingPathComponent(AntigravityProfile.dataDirectory)
            let report = try AntigravityProfile.scopedUsage(executable: executable, directory: directory)
            XCTAssertNotEqual(report.exitCode, 0)
            XCTAssertEqual(AntigravityLoginSnapshot.read(directory: directory).auth, .signedOut)
        }
    }

    func testNativeRenewalMayRotateTokensButMayNotSwitchAccountsDuringTheRead() async {
        final class Login: @unchecked Sendable {
            private let lock = NSLock()
            private var current = AntigravityLoginSnapshot(auth: .unknown, email: "one@example.test", expired: true, credentialKey: "old")
            func read() -> AntigravityLoginSnapshot { lock.withLock { current } }
            func renew(as email: String) {
                lock.withLock { current = .init(auth: .signedIn, accessToken: "fixture", email: email, credentialKey: "new") }
            }
        }
        AntigravityProtocol.handler = { request in
            request.url!.path == "/oauth2/v2/userinfo" ? (200, #"{"email":"one@example.test"}"#) : (403, "{}")
        }
        defer { AntigravityProtocol.handler = nil }
        let report = Data(nativeUsage.utf8)
        for email in ["one@example.test", "two@example.test"] {
            let login = Login()
            let status = await AntigravityQuota.check(poller: .init(defaults: nil, provider: ProviderCatalog.antigravity),
                session: mockSession(), usage: {
                    login.renew(as: email)
                    return .report(report)
                }, read: { login.read() })
            if email == "one@example.test" {
                XCTAssertTrue(status.hasCurrentQuota)
            } else {
                XCTAssertEqual(status.quotaFailure, .identityUnverified)
                XCTAssertTrue(status.limitWindows.isEmpty)
            }
        }
    }

    private func mockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AntigravityProtocol.self]
        return URLSession(configuration: config)
    }
    private static func readStream(_ stream: InputStream) -> Data {
        stream.open(); defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count <= 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }
}

private final class AntigravityProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (code, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
