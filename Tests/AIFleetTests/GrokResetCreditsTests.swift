import XCTest
@testable import AIFleet

final class GrokResetCreditsTests: XCTestCase {
    func testConsumerResetFrameCountsDistinctUnexpiredTokens() throws {
        let first = grant(id: "a", expiresAt: 200)
        let second = grant(id: "b", expiresAt: 300)
        let old = grant(id: "expired", expiresAt: 100)
        let data = frame(first + second + first + old) + trailer("0")
        let credits = try GrokResetCredits.decode(data, now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(credits.availableCount, 2)
        XCTAssertEqual(credits.earliestExpiry, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(try GrokResetCredits.decode(frame([]) + trailer("0")).availableCount, 0)
        XCTAssertThrowsError(try GrokResetCredits.decode(frame([]) + trailer("16")))
        XCTAssertThrowsError(try GrokResetCredits.decode(frame(first).dropLast()))
        XCTAssertThrowsError(try GrokResetCredits.decode(frame([0x08, 0x01])))
        XCTAssertThrowsError(try GrokResetCredits.decode(frame(first + grant(id: "a", expiresAt: 201))))
    }

    func testResetReadRequiresOneLivePersonalSubscriptionCredential() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let scope = "https://auth.x.ai::fixture"
        let live = ["key": "fixture-bearer", "expires_at": "2099-12-10T13:00:00Z", "email": "grok@example.test"]
        XCTAssertEqual(GrokResetCredits.credential(in: [scope: live], now: now)?.email, "grok@example.test")
        XCTAssertNil(GrokResetCredits.credential(in: [scope: live, scope + "-other": live], now: now))
        XCTAssertNil(GrokResetCredits.credential(in: [scope: ["key": "fixture-bearer", "principal_type": "team"]], now: now))
        XCTAssertNil(GrokResetCredits.credential(in: [scope: ["key": "xai-management-key"]], now: now))
        XCTAssertNil(GrokResetCredits.credential(in: [scope: ["key": "fixture-bearer", "expires_at": "2025-12-10T13:00:00Z"]], now: now))
    }

    private func grant(id: String, expiresAt: UInt16) -> [UInt8] {
        let seconds = expiresAt < 128 ? [UInt8(expiresAt)] : [UInt8(expiresAt & 0x7f) | 0x80, UInt8(expiresAt >> 7)]
        let timestamp = [0x08] + seconds
        let token = [0x52, UInt8(id.utf8.count)] + Array(id.utf8) + [0xf2, 0x01, UInt8(timestamp.count)] + timestamp
        return [0x52, UInt8(token.count)] + token
    }

    private func frame(_ bytes: [UInt8], flags: UInt8 = 0) -> Data {
        Data([flags, 0, 0, 0, UInt8(bytes.count)] + bytes)
    }

    private func trailer(_ status: String) -> Data {
        frame(Array("grpc-status: \(status)\r\n".utf8), flags: 0x80)
    }
}
