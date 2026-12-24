import AppKit
import ScriptingBridge
// A stand-in for the session engine in the update trial: a helper inside the app bundle that
// uses the same system calls, so macOS lists it as a second application with the bundle's
// identifier, and that never reads an incoming Apple event. It ends with the app that started it.
let owner = Int32(CommandLine.arguments[1])!
_ = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
let bridge = SBApplication(processIdentifier: owner)
let event = NSAppleEventDescriptor(eventClass: 0x74657374, eventID: 0x6e6f6f70,
                                   targetDescriptor: NSAppleEventDescriptor(processIdentifier: owner),
                                   returnID: -1, transactionID: 0)
_ = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1)
_ = bridge?.isRunning
while getppid() == owner { sleep(1) }
