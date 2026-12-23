import AppKit
import SwiftUI
import XCTest
@testable import AIFleet

/// The menu grows with its rows up to its height limit, and only then do the rows scroll.
/// Everything here is laid out off screen.
final class MenuHeightLimitTests: XCTestCase {
    private final class Rows: ObservableObject {
        @Published var count: Int
        init(_ count: Int) { self.count = count }
    }

    /// A menu in small: a header and a footer of fixed height around rows of 30 points.
    private struct Menu: View {
        static let header: CGFloat = 61, footer: CGFloat = 43, padding: CGFloat = 10, row: CGFloat = 30
        static let chrome = header + footer + 2 * padding
        @ObservedObject var rows: Rows
        let limit: CGFloat

        var body: some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.header)
                MenuRowsViewport {
                    VStack(spacing: 0) {
                        ForEach(0..<rows.count, id: \.self) { _ in Color.clear.frame(height: Self.row) }
                    }
                }
                .padding(.vertical, Self.padding)
                Color.clear.frame(height: Self.footer)
            }
            .frame(width: FleetMenuLayout.width)
            .menuHeightLimit(limit)
        }
    }

    private func descendants<T: NSView>(of view: NSView, _ type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: $0, type) }
    }

    @MainActor
    private func host(_ rows: Rows, limit: CGFloat) -> (NSHostingController<Menu>, NSWindow) {
        let host = NSHostingController(rootView: Menu(rows: rows, limit: limit))
        host.sizingOptions = [.preferredContentSize]
        // Never ordered in: the window only gives the views a place to lay out.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: FleetMenuLayout.width, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentViewController = host
        return (host, window)
    }

    @MainActor
    private func settle(_ host: NSHostingController<Menu>, _ window: NSWindow) {
        for _ in 0..<12 {
            host.view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            window.setContentSize(host.view.fittingSize)
        }
    }

    func testTheLimitIsNinetyPercentOfTheVisibleHeight() {
        XCTAssertEqual(FleetMenuLayout.heightLimit(visibleHeight: 949), 854, "A 14-inch laptop at its default size")
        XCTAssertEqual(FleetMenuLayout.heightLimit(visibleHeight: 715), 643, "A small laptop screen")
        XCTAssertEqual(FleetMenuLayout.heightLimit(visibleHeight: 1415), 1273, "A large display")
        XCTAssertEqual(FleetMenuLayout.rowsBudget(limit: 854, chrome: 124), 730)
        XCTAssertEqual(FleetMenuLayout.rowsBudget(limit: 200, chrome: 124), FleetMenuLayout.minimumRows)
    }

    @MainActor
    func testTheMenuGrowsToItsLimitAndOnlyThenScrolls() throws {
        for visible in [715.0, 949, 1415] {
            let limit = FleetMenuLayout.heightLimit(visibleHeight: visible)
            // The most rows that still fit under the limit, then one more, then many.
            let fitting = Int((limit - Menu.chrome) / Menu.row)
            for (count, scrolls) in [(1, false), (fitting / 2, false), (fitting, false), (fitting + 1, true), (3 * fitting, true)] {
                let (host, window) = host(Rows(count), limit: limit)
                defer { window.contentViewController = nil }
                settle(host, window)
                let natural = Menu.chrome + CGFloat(count) * Menu.row
                XCTAssertEqual(host.view.fittingSize.height, min(natural, limit), accuracy: 0.5,
                               "\(count) rows on a screen of \(visible): the menu is as tall as its content, up to the limit")
                let scroll = try XCTUnwrap(descendants(of: host.view, NSScrollView.self).first)
                XCTAssertEqual(scroll.frame.height, min(natural, limit) - Menu.chrome, accuracy: 0.5)
                let overflow = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
                if scrolls {
                    XCTAssertGreaterThan(overflow, 1, "Past the limit the rows scroll")
                    XCTAssertTrue(scroll.hasVerticalScroller)
                } else {
                    XCTAssertEqual(overflow, 0, accuracy: 0.5, "\(count) rows on \(visible): nothing to scroll")
                    XCTAssertFalse(scroll.hasVerticalScroller, "Rows that fit have no scroll bar to flash")
                }
            }
        }
    }

    @MainActor
    func testAMenuOverItsLimitOpensAtItsFinalHeight() {
        let limit = FleetMenuLayout.heightLimit(visibleHeight: 715)
        let many = 3 * Int((limit - Menu.chrome) / Menu.row)
        // An earlier opening measured the parts around the rows.
        let (first, firstWindow) = host(Rows(many), limit: limit)
        settle(first, firstWindow)
        firstWindow.contentViewController = nil

        // The next opening is a new view, as the menu is rebuilt each time it opens.
        let (second, window) = host(Rows(many), limit: limit)
        defer { window.contentViewController = nil }
        second.view.layoutSubtreeIfNeeded()
        let opened = second.view.fittingSize.height
        settle(second, window)
        XCTAssertEqual(second.view.fittingSize.height, limit, accuracy: 0.5)
        XCTAssertEqual(opened, limit, accuracy: 0.5, "The first layout already has the final height: nothing jumps after opening")
    }

    @MainActor
    func testGrowingAndShrinkingRowsCrossTheLimitBothWays() throws {
        let limit = FleetMenuLayout.heightLimit(visibleHeight: 715)
        let fitting = Int((limit - Menu.chrome) / Menu.row)
        let rows = Rows(3)
        let (host, window) = host(rows, limit: limit)
        defer { window.contentViewController = nil }
        settle(host, window)
        let scroll = try XCTUnwrap(descendants(of: host.view, NSScrollView.self).first)
        for count in [fitting, fitting + 1, fitting + 30, fitting + 1, fitting, 2, fitting + 5, fitting] {
            rows.count = count
            settle(host, window)
            let natural = Menu.chrome + CGFloat(count) * Menu.row
            XCTAssertEqual(host.view.fittingSize.height, min(natural, limit), accuracy: 0.5, "\(count) rows")
            XCTAssertEqual(scroll.hasVerticalScroller, natural > limit, "\(count) rows")
            if natural <= limit {
                XCTAssertEqual(scroll.documentView?.frame.height ?? 0, scroll.contentView.bounds.height, accuracy: 0.5,
                               "\(count) rows fit again, so no room for the fade is left to scroll through")
                XCTAssertEqual(scroll.contentView.bounds.origin.y, 0, accuracy: 0.5)
            }
        }
        XCTAssertTrue(descendants(of: host.view, NSScrollView.self).first === scroll, "The rows are never rebuilt on the way")
    }
}
