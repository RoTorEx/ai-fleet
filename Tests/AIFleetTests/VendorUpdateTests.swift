import XCTest
@testable import AIFleet

final class VendorUpdateTests: XCTestCase {
    func testBrewOutdatedKeepsOnlyProviderPackagesAndSkipsPinned() {
        let json = """
        {"formulae":[
          {"name":"kimi-code","installed_versions":["2.8.1"],"current_version":"2.9.1","pinned":false},
          {"name":"qwen-code","installed_versions":["0.28.4"],"current_version":"0.29.6","pinned":true},
          {"name":"git","installed_versions":["2.56.0"],"current_version":"2.56.1","pinned":false}],
         "casks":[
          {"name":"antigravity-cli","installed_versions":["1.5.20,6722198040346624"],"current_version":"1.5.27,6126849739325440"},
          {"name":"claude-code@latest","installed_versions":["2.1.332"],"current_version":"2.1.340"},
          {"name":"slack","installed_versions":["4.52.171"],"current_version":"4.53.304"}]}
        """
        let updates = VendorUpdateCatalog.sorted(VendorUpdateCatalog.brewUpdates(Data(json.utf8)))
        XCTAssertEqual(updates.map(\.id), ["cask:antigravity-cli", "cask:claude-code@latest", "formula:kimi-code"])
        XCTAssertEqual(updates.map(\.providerID), ["antigravity", "claude", "kimi"])
        XCTAssertEqual(updates[0].versions, "1.5.20 → 1.5.27")
    }

    func testNpmOutdatedMapsGlobalProviderPackages() {
        let json = """
        {"@qwen-code/qwen-code":{"current":"0.29.1","wanted":"0.29.7","latest":"0.29.7"},
         "npm":{"current":"11.20.0","wanted":"12.2.3","latest":"12.2.3"},
         "@openai/codex":{"current":"0.175.0","wanted":"0.175.0","latest":"0.175.0"}}
        """
        let updates = VendorUpdateCatalog.npmUpdates(Data(json.utf8))
        XCTAssertEqual(updates.map(\.id), ["npm:@qwen-code/qwen-code"])
        XCTAssertEqual(VendorUpdateCatalog.upgradeArguments(updates[0]), ["install", "--global", "@qwen-code/qwen-code@0.29.7"])
    }

    func testMalformedOutputOffersNothing() {
        XCTAssertTrue(VendorUpdateCatalog.brewUpdates(Data("Error: no network".utf8)).isEmpty)
        XCTAssertTrue(VendorUpdateCatalog.npmUpdates(Data()).isEmpty)
    }

    func testUpgradeKeepsPreviousFormulaFilesAndNamesTheCask() {
        let formula = VendorUpdate(providerID: "kimi", package: .formula("kimi-code"), installed: "2.8.1", latest: "2.9.1")
        let cask = VendorUpdate(providerID: "codex", package: .cask("codex"), installed: "0.174.0", latest: "0.175.0")
        XCTAssertEqual(VendorUpdateCatalog.upgradeArguments(formula), ["upgrade", "--formula", "kimi-code"])
        XCTAssertEqual(VendorUpdateCatalog.upgradeArguments(cask), ["upgrade", "--cask", "--greedy", "codex"])
        let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
        XCTAssertEqual(VendorUpdateRunner.environment(for: brew)["HOMEBREW_NO_INSTALL_CLEANUP"], "1")
    }

    func testOnlySessionsThatWouldLoseFilesDelayAnUpdate() {
        func process(_ pid: Int32, _ executable: String, _ provider: String) -> CodexProcess {
            CodexProcess(pid: pid, uid: 501, terminal: "tty:1", started: "\(pid)", executable: executable, detectedProvider: provider)
        }
        let processes = [
            process(10, "/opt/homebrew/Caskroom/codex/0.174.0/bin/codex", "codex"),
            process(11, "/Applications/Codex.app/Contents/Resources/codex", "codex"),
            process(12, "/opt/homebrew/Caskroom/antigravity-cli/1.5.20,1/antigravity", "antigravity"),
            process(13, "/opt/homebrew/bin/node", "qwen"),
            process(14, "/opt/homebrew/bin/node", "kimi"),
        ]
        let codex = VendorUpdate(providerID: "codex", package: .cask("codex"), installed: "0.174.0", latest: "0.175.0")
        let qwen = VendorUpdate(providerID: "qwen", package: .npm("@qwen-code/qwen-code"), installed: "0.29.1", latest: "0.29.7")
        let kimi = VendorUpdate(providerID: "kimi", package: .formula("kimi-code"), installed: "2.8.1", latest: "2.9.1")
        XCTAssertEqual(VendorUpdateCatalog.blockingSessions(for: codex, processes: processes, brewPrefix: "/opt/homebrew"), 1)
        XCTAssertEqual(VendorUpdateCatalog.blockingSessions(for: qwen, processes: processes, brewPrefix: "/opt/homebrew"), 1)
        XCTAssertEqual(VendorUpdateCatalog.blockingSessions(for: kimi, processes: processes, brewPrefix: "/opt/homebrew"), 0)
        // Sessions left on a version Homebrew already removed lose nothing more.
        let antigravity = VendorUpdate(providerID: "antigravity", package: .cask("antigravity-cli"),
                                       installed: "1.5.27,2", latest: "1.5.30,3")
        XCTAssertEqual(VendorUpdateCatalog.blockingSessions(for: antigravity, processes: processes, brewPrefix: "/opt/homebrew"), 0)
    }

    /// Set FLEET_TEST_LIVE_UPDATES=1 to ask the installed Homebrew and npm. Nothing is installed.
    func testLiveCheckReadsInstalledPackageManagers() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FLEET_TEST_LIVE_UPDATES"] == "1")
        let updates = VendorUpdateRunner.available()
        for update in updates { print("live update: \(update.id) \(update.versions)") }
        XCTAssertTrue(updates.allSatisfy { VendorUpdateCatalog.provider(for: $0.package) == $0.providerID })
    }
}
