import AppKit

@MainActor
final class RekordAppDelegate: NSObject, NSApplicationDelegate {
    private let coordinator = AppCoordinator()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu Bar-only app (no Dock icon)
        NSApp.setActivationPolicy(.accessory)
        coordinator.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct RekordMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = RekordAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
