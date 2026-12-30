import AppKit
import Darwin

@main
enum SmartStickyApp {
    @MainActor
    static func main() {
        SelfTestMode.handleCommandLineIfRequested()
        SnapshotMode.handleCommandLineIfRequested()
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}
