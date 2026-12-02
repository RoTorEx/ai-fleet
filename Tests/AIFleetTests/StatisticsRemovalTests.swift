import XCTest
@testable import AIFleet

final class StatisticsRemovalTests: XCTestCase {
    func testPurgeRemovesStatisticsStorageAndKeepsEverythingElse() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let suite = TestDefaults.suite("statistics-removal")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        for name in StatisticsRemoval.files + ["config.json"] {
            try Data("fixture".utf8).write(to: support.appendingPathComponent(name))
        }
        for key in StatisticsRemoval.preferenceKeys + ["monitoring.quotaPollMinutes"] { defaults.set(1, forKey: key) }

        StatisticsRemoval.purge(support: support, defaults: defaults)
        StatisticsRemoval.purge(support: support, defaults: defaults)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["config.json"])
        XCTAssertTrue(StatisticsRemoval.preferenceKeys.allSatisfy { defaults.object(forKey: $0) == nil })
        XCTAssertEqual(defaults.integer(forKey: "monitoring.quotaPollMinutes"), 1)
    }
}
