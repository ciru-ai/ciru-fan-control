import AppKit
import SwiftUI

@MainActor
final class FanAppDelegate: NSObject, NSApplicationDelegate {
    let monitor = FanMonitor()

    func applicationWillTerminate(_ notification: Notification) {
        monitor.terminate()
    }
}

@main
struct CiruFanApp: App {
    @NSApplicationDelegateAdaptor(FanAppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Ciru Fan Control", systemImage: "fanblades") {
            FanPanel(monitor: delegate.monitor)
        }
        .menuBarExtraStyle(.window)
    }
}
