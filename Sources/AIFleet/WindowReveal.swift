import AppKit
import CoreGraphics

/// Brings the user to an agent's terminal window after a notification click: the window's
/// Space comes forward even when macOS is set not to switch Spaces on app activation, and the
/// pointer moves into the window, so its display takes keyboard and mouse input.
///
/// Only a notification click may call this. Activating iTerm2 alone cannot change Spaces when
/// "switch to a Space with open windows for the application" is off, so the window is fronted
/// through SkyLight, the same private call window switchers use. If the symbols are missing on a
/// future macOS, the jump still selects the pane and only the Space change is lost.
enum WindowReveal {
    private typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError
    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias PostEventRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let userGenerated: UInt32 = 0x200

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let setFront: SetFrontProcess? = symbol("_SLPSSetFrontProcessWithOptions")
    private static let postEvent: PostEventRecord? = symbol("SLPSPostEventRecordTo")
    // Swift hides this deprecated HIServices call; SkyLight still addresses processes by serial number.
    private static let processForPID: ProcessForPID? = symbol("GetProcessForPID", in: dlopen(nil, RTLD_LAZY))

    private static func symbol<T>(_ name: String, in library: UnsafeMutableRawPointer? = skyLight) -> T? {
        guard let library, let pointer = dlsym(library, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    /// False when the window could not be found or brought forward; the caller reports it.
    @MainActor @discardableResult
    static func reveal(windowID: UInt32) -> Bool {
        guard let info = description(of: windowID), let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return false }
        var psn = ProcessSerialNumber()
        guard let processForPID, processForPID(pid, &psn) == noErr, let setFront,
              setFront(&psn, windowID, userGenerated) == .success else { return false }
        // Only a window that came forward and became key takes the pointer.
        guard makeKey(windowID, psn: &psn) else { return true }
        if let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
            .flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }) {
            movePointer(into: bounds)
        }
        return true
    }

    /// The description of exactly this window, whatever Space it is on.
    static func description(of windowID: UInt32) -> [String: Any]? {
        // The array holds raw CGWindowID values, not objects, as the API expects.
        var value = UnsafeRawPointer(bitPattern: UInt(windowID))
        guard value != nil, let ids = CFArrayCreate(nil, &value, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]] else { return nil }
        return list.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }
    }

    /// The event record WindowServer sends when a window is clicked; it makes the window key.
    private static func makeKey(_ windowID: UInt32, psn: inout ProcessSerialNumber) -> Bool {
        guard let postEvent else { return false }
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: windowID) { bytes.replaceSubrange(0x3c..<0x40, with: $0) }
        bytes.replaceSubrange(0x20..<0x30, with: repeatElement(0xff, count: 0x10))
        var delivered = true
        for phase: UInt8 in [0x01, 0x02] {
            bytes[0x08] = phase
            delivered = bytes.withUnsafeMutableBufferPointer { postEvent(&psn, $0.baseAddress!) } == .success && delivered
        }
        return delivered
    }

    /// Leaves the pointer alone when it is already over the window.
    static func pointerTarget(current: CGPoint, window: CGRect) -> CGPoint? {
        guard window.width > 0, window.height > 0, !window.contains(current) else { return nil }
        return CGPoint(x: window.midX, y: window.midY)
    }

    private static func movePointer(into window: CGRect) {
        // CGEvent and CGWindow bounds share the global top-left coordinate space.
        guard let current = CGEvent(source: nil)?.location,
              let target = pointerTarget(current: current, window: window) else { return }
        CGWarpMouseCursorPosition(target)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
