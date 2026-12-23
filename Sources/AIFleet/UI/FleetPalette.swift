import AppKit
import SwiftUI

enum FleetMenuLayout {
    static let width: CGFloat = 354
    /// The menu grows with its content up to this share of the visible height of its screen.
    static let screenShare: CGFloat = 0.9
    /// The rows never get less than this, however small the screen.
    static let minimumRows: CGFloat = 160

    /// The tallest the whole menu may be on a screen with this visible height.
    static func heightLimit(visibleHeight: CGFloat) -> CGFloat { floor(visibleHeight * screenShare) }

    /// What is left for the rows once the header, tabs and footer took `chrome`.
    static func rowsBudget(limit: CGFloat, chrome: CGFloat) -> CGFloat { max(minimumRows, limit - chrome) }
}

enum FleetPalette {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let border = Color(nsColor: .separatorColor)
    static let divider = Color(nsColor: .separatorColor)
    static let label = Color.secondary
    static let value = Color.primary
    static let command = Color.primary
    static let hoverCommand = Color.primary
    static let muted = Color.secondary
    static let faint = Color(nsColor: .tertiaryLabelColor)
    static let ready = Color(nsColor: .systemGreen)
    static let update = Color.secondary
    // Selected option 03: Amber warnings and Vermilion critical states.
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 1, green: 179.0 / 255, blue: 71.0 / 255, alpha: 1)
        }
        return NSColor(srgbRed: 145.0 / 255, green: 84.0 / 255, blue: 0, alpha: 1)
    })
    static let danger = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 1, green: 102.0 / 255, blue: 91.0 / 255, alpha: 1)
        }
        return NSColor(srgbRed: 161.0 / 255, green: 45.0 / 255, blue: 36.0 / 255, alpha: 1)
    })
    static let page = Color.primary.opacity(0.07)
}
