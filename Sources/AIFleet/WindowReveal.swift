import AppKit
import ApplicationServices
import CoreGraphics

/// Brings the user to an agent's terminal window after a notification click: the window's
/// Space comes forward even when macOS is set not to switch Spaces on app activation, and the
/// pointer moves into the window, so its display takes keyboard and mouse input.
///
/// Only a notification click may call this. Activating iTerm2 alone cannot change Spaces when
/// "switch to a Space with open windows for the application" is off or when another iTerm2
/// window is already on the current Space. We explicitly switch the window's display to its
/// Space via SkyLight, front the exact window by number, raise it via Accessibility when
/// permitted, and finally move the pointer onto the window's display.
enum WindowReveal {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyManagedDisplayForWindow = @convention(c) (Int32, UInt32) -> Unmanaged<CFString>?
    private typealias GetCurrentSpace = @convention(c) (Int32, CFString) -> UInt64
    private typealias SetCurrentSpace = @convention(c) (Int32, CFString, UInt64) -> Void
    private typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError
    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias PostEventRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias AXWindowForElement = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let userGenerated: UInt32 = 0x200
    private static let allSpacesMask: Int32 = 0x7

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let mainConnectionID: MainConnectionID? = symbol("SLSMainConnectionID")
    private static let copySpacesForWindows: CopySpacesForWindows? = symbol("SLSCopySpacesForWindows")
    private static let copyManagedDisplayForWindow: CopyManagedDisplayForWindow? = symbol("SLSCopyManagedDisplayForWindow")
    private static let getCurrentSpace: GetCurrentSpace? = symbol("SLSManagedDisplayGetCurrentSpace")
    private static let setCurrentSpace: SetCurrentSpace? = symbol("SLSManagedDisplaySetCurrentSpace")
    private static let setFront: SetFrontProcess? = symbol("_SLPSSetFrontProcessWithOptions")
    private static let postEvent: PostEventRecord? = symbol("SLPSPostEventRecordTo")
    // Swift hides this deprecated HIServices call; SkyLight still addresses processes by serial number.
    private static let processForPID: ProcessForPID? = symbol("GetProcessForPID", in: dlopen(nil, RTLD_LAZY))
    private static let axWindowID: AXWindowForElement? = symbol("_AXUIElementGetWindow", in: dlopen(nil, RTLD_LAZY))

    private static func symbol<T>(_ name: String, in library: UnsafeMutableRawPointer? = skyLight) -> T? {
        guard let library, let pointer = dlsym(library, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    /// False when the window could not be found or brought forward; the caller reports it.
    @MainActor @discardableResult
    static func reveal(windowID: UInt32) -> Bool {
        guard let info = description(of: windowID),
              let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return false }

        // 1. Switch the window's owning display to its Space if it lives on an inactive Space.
        let switchedSpace = switchToWindowSpaceIfNeeded(windowID: windowID, info: info)

        // 2. Front the exact window via SkyLight and make it key.
        var psn = ProcessSerialNumber()
        let fronted: Bool
        let keyed: Bool
        if let processForPID, processForPID(pid, &psn) == noErr, let setFront,
           setFront(&psn, windowID, userGenerated) == .success {
            fronted = true
            keyed = makeKey(windowID, psn: &psn)
        } else {
            fronted = false
            keyed = false
        }

        // 3. Raise the specific window via Accessibility (when granted) and ensure the owning app
        //    is active on the now-current Space as a reliable fallback if SkyLight symbols change.
        let raisedAX = raiseViaAccessibility(pid: pid, windowID: windowID)
        if !fronted || !keyed || switchedSpace {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }

        guard fronted || raisedAX || switchedSpace else { return false }

        // 4. Move the pointer onto the window's display using fresh bounds after Space switching.
        let latest = description(of: windowID) ?? info
        if let bounds = (latest[kCGWindowBounds as String] as? NSDictionary)
            .flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }) {
            movePointer(into: bounds)
        }
        return true
    }

    /// Switches the target window's display to the Space containing `windowID` when off-screen.
    private static func switchToWindowSpaceIfNeeded(windowID: UInt32, info: [String: Any]) -> Bool {
        if (info[kCGWindowIsOnscreen as String] as? Bool) == true { return false }
        guard let mainConnectionID, let copySpacesForWindows, let copyManagedDisplayForWindow,
              let getCurrentSpace, let setCurrentSpace else { return false }
        let cid = mainConnectionID()
        let ids = [NSNumber(value: windowID)] as CFArray
        guard let spaces = copySpacesForWindows(cid, allSpacesMask, ids)?.takeRetainedValue() as? [NSNumber],
              let targetSpace = spaces.first?.uint64Value, targetSpace != 0,
              let displayUUID = copyManagedDisplayForWindow(cid, windowID)?.takeRetainedValue() else {
            return false
        }
        let currentSpace = getCurrentSpace(cid, displayUUID)
        guard currentSpace != targetSpace else { return false }
        setCurrentSpace(cid, displayUUID, targetSpace)
        return true
    }

    /// Raises the exact `windowID` via Accessibility if the app has Accessibility permission.
    private static func raiseViaAccessibility(pid: pid_t, windowID: UInt32) -> Bool {
        guard let axWindowID, AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let windows = rawWindows as? [AXUIElement] else { return false }
        for window in windows {
            var candidate: CGWindowID = 0
            if axWindowID(window, &candidate) == .success, candidate == windowID {
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                return true
            }
        }
        return false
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
