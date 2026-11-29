import CoreGraphics
import XCTest
@testable import AIFleet

final class WindowRevealTests: XCTestCase {
    func testPointerMovesIntoTheWindowOnlyWhenOutsideIt() {
        let window = CGRect(x: 1600, y: 100, width: 800, height: 600)
        XCTAssertEqual(WindowReveal.pointerTarget(current: CGPoint(x: 200, y: 300), window: window), CGPoint(x: 2000, y: 400))
        XCTAssertNil(WindowReveal.pointerTarget(current: CGPoint(x: 1700, y: 200), window: window), "Do not yank a pointer already inside")
        XCTAssertNil(WindowReveal.pointerTarget(current: .zero, window: .zero))
    }
}
