import AppKit

// Telun Phone / Telun Messages (2026-11-23): an icon in the Dock, Launchpad and Spotlight that opens
// its window in Telun. It reads and sends nothing; Telun owns the phone, the keys and the data.
// It stays in the Dock while its window is open (so it can be kept there), a click on the icon brings
// the window back, and it quits when Telun closes the window or quits. Which window: TelunLink in
// this launcher's Info.plist; Telun says "closed" with a distributed notification naming it.
final class LauncherDelegate: NSObject, NSApplicationDelegate {
    let link = Bundle.main.object(forInfoDictionaryKey: "TelunLink") as? String ?? "telun://phone"
    private var window: String { URL(string: link)?.host ?? "phone" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.bridgey.mac.phoneApps.windowClosed"), object: nil, queue: .main
        ) { [weak self] note in
            if note.object as? String == self?.window { NSApp.terminate(nil) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "dev.bridgey.mac" { NSApp.terminate(nil) }
        }
        openWindow()
    }

    /// A click on the Dock icon while running: the window again, in front.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        openWindow()
    }

    private func openWindow() {
        guard let url = URL(string: link) else { NSApp.terminate(nil); return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration) { _, error in
            if let error {
                NSLog("Telun launcher could not open %@: %@", self.link, String(describing: error))
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }
}

let delegate = LauncherDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.run()
