import XCTest
@testable import AIFleet

final class AntigravityNativeLoginTests: XCTestCase {
    private func login(_ email: String, refresh: String = "refresh") -> Data {
        Data(#"{"token":{"access_token":"access-\#(email)","token_type":"Bearer","refresh_token":"\#(refresh)-\#(email)","expiry":"2026-12-09T13:00:00Z","expires_in":3599},"auth_method":"oauth-personal","id_token_email":"\#(email)"}"#.utf8)
    }

    func testDecodeAcceptsKeychainAndFileFormsAndRejectsIncompleteLogins() {
        let json = login("main@example.test")
        XCTAssertEqual(AntigravityNativeLogin.decode(Data(AntigravityNativeLogin.encoded(json).utf8)), json)
        XCTAssertEqual(AntigravityNativeLogin.decode(json), json)
        XCTAssertEqual(AntigravityNativeLogin.email(json), "main@example.test")
        XCTAssertNil(AntigravityNativeLogin.decode(Data(#"{"token":{"access_token":"a"},"id_token_email":"x@example.test"}"#.utf8)))
        XCTAssertNil(AntigravityNativeLogin.decode(Data("go-keyring-base64:not base64".utf8)))
    }

    @MainActor
    func testSwitchKeepsTheReplacedLoginAndPutsTheChosenOneInKeychain() throws {
        let suite = TestDefaults.suite("antigravity-native-switch")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = FleetAccount(id: UUID().uuidString, badgeIndex: 0, name: "Personal", email: "main@example.test",
                                connections: [.global("antigravity")])
        let second = FleetAccount(id: UUID().uuidString, badgeIndex: 3, name: "Secondary", email: "second@example.test",
                                  connections: [ProviderConnection(id: UUID().uuidString, providerID: "antigravity",
                                                                   configDirectory: nil, globalAssociation: true)])
        // The second account signed in through Fleet and owns a file profile.
        let secondProfile = ProviderLaunchProfile(providerID: "antigravity", accountID: second.id, email: second.email,
                                                  native: false, credentialHomeID: UUID().uuidString)
        try ProviderTerminalLaunch.prepare(secondProfile, home: root)
        try AntigravityNativeLogin.save(login(second.email), to: ProviderTerminalLaunch.directory(secondProfile, home: root))
        defaults.set(try JSONEncoder().encode([secondProfile]), forKey: ProviderTerminalLaunch.defaultsKey)
        let store = ProviderLaunchStore(defaults: defaults, home: root)

        try store.antigravityKeychain.write(login(main.email, refresh: "fresh"))
        try store.switchAntigravityLogin(to: second, accounts: [main, second])
        XCTAssertEqual(try store.antigravityKeychain.read().flatMap(AntigravityNativeLogin.email), second.email)
        XCTAssertEqual(store.selected["antigravity"], second.id)
        // The main login moved into its own new profile instead of being lost.
        let mainProfile = try XCTUnwrap(store.profile("antigravity", accountID: main.id))
        XCTAssertFalse(mainProfile.native)
        let saved = try AntigravityNativeLogin.load(from: ProviderTerminalLaunch.directory(mainProfile, home: root))
        XCTAssertEqual(saved, login(main.email, refresh: "fresh"))

        // Switching back restores it and keeps the second account's possibly renewed login.
        try store.antigravityKeychain.write(login(second.email, refresh: "renewed"))
        try store.switchAntigravityLogin(to: main, accounts: [main, second])
        XCTAssertEqual(try store.antigravityKeychain.read(), login(main.email, refresh: "fresh"))
        XCTAssertEqual(try AntigravityNativeLogin.load(from: ProviderTerminalLaunch.directory(secondProfile, home: root)),
                       login(second.email, refresh: "renewed"))
        XCTAssertEqual(store.selected["antigravity"], main.id)
    }

    @MainActor
    func testAStoreForAnotherHomeNeverTouchesTheRealKeychain() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let store = ProviderLaunchStore(defaults: UserDefaults(suiteName: TestDefaults.suite("antigravity-keychain-scope"))!, home: root)
        XCTAssertNil(try store.antigravityKeychain.read())
    }

    @MainActor
    func testSwitchRefusesToOverwriteALoginNoAccountHolds() throws {
        let suite = TestDefaults.suite("antigravity-native-unknown")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let second = FleetAccount(id: UUID().uuidString, badgeIndex: 3, name: "Secondary", email: "second@example.test",
                                  connections: [.global("antigravity")])
        let store = ProviderLaunchStore(defaults: defaults, home: root)
        let stranger = login("stranger@example.test")
        try store.antigravityKeychain.write(stranger)
        XCTAssertThrowsError(try store.switchAntigravityLogin(to: second, accounts: [second]))
        XCTAssertEqual(try store.antigravityKeychain.read(), stranger)
        XCTAssertNil(store.selected["antigravity"])
    }
}
