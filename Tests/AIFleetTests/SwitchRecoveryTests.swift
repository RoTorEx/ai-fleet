import Foundation
import XCTest
@testable import AIFleet

final class SwitchRecoveryTests: XCTestCase {
    func testTransitionLockExcludesLaunchAndOtherSwitchButReleasesAfterFailure() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let lock = try ProviderTransitionLock(provider: "codex", home: root, exclusive: true)
            XCTAssertThrowsError(try ProviderTransitionLock(provider: "codex", home: root, exclusive: false))
            XCTAssertThrowsError(try ProviderTransitionLock(provider: "codex", home: root, exclusive: true))
            XCTAssertNoThrow(try ProviderTransitionLock(provider: "claude", home: root, exclusive: true))
            withExtendedLifetime(lock) {}
        }
        XCTAssertNoThrow(try ProviderTransitionLock(provider: "codex", home: root, exclusive: false))
    }

    func testInventoryRecognizesVersionedClaudeButNeverArbitraryNode() {
        let version = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/claude/versions/2.1.fixture").path
        XCTAssertEqual(CodexProcessControl.provider(executable: version, script: nil), "claude")
        XCTAssertNil(CodexProcessControl.provider(executable: "/usr/bin/node", script: "/unrelated/claude-project/server.js"))
        XCTAssertNil(CodexProcessControl.provider(executable: "/bin/sleep", script: nil))
    }

    func testAttentionUsesErrorsBeforeWarningsAndIgnoresInformationalNotes() {
        let info = MenuStatusNote(label: "Codex", text: "Setup hint", severity: .info)
        let warning = MenuStatusNote(label: "Claude", text: "Quota delayed", severity: .warning)
        let error = MenuStatusNote(label: "Codex", text: "Switch failed", severity: .error)
        XCTAssertNil(MenuStatusNote.attention(in: [info]))
        XCTAssertEqual(MenuStatusNote.attention(in: [info, warning]), .warning)
        XCTAssertEqual(MenuStatusNote.attention(in: [warning, error]), .error)
        XCTAssertEqual(MenuStatusNote.attention(in: [error, warning]), .error)
        XCTAssertNil(MenuStatusNote.attention(in: []))
    }
}
