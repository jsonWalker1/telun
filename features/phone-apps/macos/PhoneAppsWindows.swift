import AppKit
import SwiftUI

/// The Phone and Messages windows: phone-shaped, one of each, reopened where they were.
@MainActor
final class PhoneAppsWindows {
    private let store: PhoneAppsStore
    private let calendar: CalendarAvailability
    private let actions: () -> PhoneAppsActions
    let navigation = MessagesNavigation()
    private var phone: NSWindow?
    private var messages: NSWindow?

    init(store: PhoneAppsStore, calendar: CalendarAvailability, actions: @escaping () -> PhoneAppsActions) {
        self.store = store
        self.calendar = calendar
        self.actions = actions
    }

    func showPhone() {
        if phone == nil {
            let window = makeWindow(title: "Phone", autosave: "TelunPhoneWindow", size: NSSize(width: 380, height: 620), minimum: NSSize(width: 340, height: 480))
            window.contentView = NSHostingView(rootView: PhoneAppView(store: store, calendar: calendar, actions: actions(for: window)))
            phone = window
        }
        present(phone)
    }

    /// [address]: open that conversation (a new one when there is no thread with it yet).
    func showMessages(address: String? = nil) {
        if messages == nil {
            let window = makeWindow(title: "Messages", autosave: "TelunMessagesWindow", size: NSSize(width: 760, height: 560), minimum: NSSize(width: 620, height: 420))
            window.contentView = NSHostingView(rootView: MessagesAppView(store: store, calendar: calendar, navigation: navigation, actions: actions(for: window)))
            messages = window
        }
        if let address { navigation.open(address, store: store) }
        present(messages)
    }

    func closeAll() {
        phone?.close()
        messages?.close()
    }

    /// The window's subtitle is the phone (and, in Phone, your next meeting).
    private func actions(for window: NSWindow) -> PhoneAppsActions {
        var actions = actions()
        actions.subtitle = { [weak window] in window?.subtitle = $0 }
        return actions
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        if window.subtitle.isEmpty { window.subtitle = store.phoneName }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(title: String, autosave: String, size: NSSize, minimum: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = minimum
        window.center()
        window.setFrameAutosaveName(autosave)
        // The Telun Phone / Telun Messages launcher stays in the Dock while its window is open.
        let name = title.lowercased()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("dev.bridgey.mac.phoneApps.windowClosed"), object: name, userInfo: nil, deliverImmediately: true)
        }
        return window
    }
}

/// `telun://phone` and `telun://messages[?to=<number>]`: what the Telun Phone and Telun Messages
/// launchers (or a link) ask for. Only a window opens; nothing is read or sent because of a link.
enum TelunAppLink: Equatable {
    case phone
    case messages(to: String?)

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "telun" else { return nil }
        switch url.host?.lowercased() {
        case "phone": self = .phone
        case "messages":
            let to = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "to" }?.value
            self = .messages(to: to.flatMap(normalizedPhoneNumber))
        default: return nil
        }
    }
}

/// Telun Phone and Telun Messages in ~/Applications (Launchpad, Spotlight, the Dock), copied from
/// Telun's own Resources; replaced on every copy so they follow Telun's version.
enum PhoneAppsLaunchers {
    static var destination: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    }

    static var bundled: [URL] {
        let folder = Bundle.main.resourceURL?.appendingPathComponent("Launchers", isDirectory: true)
        return folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?
            .filter { $0.pathExtension == "app" }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
    }

    static var installed: Bool {
        !bundled.isEmpty && bundled.allSatisfy { FileManager.default.fileExists(atPath: destination.appendingPathComponent($0.lastPathComponent).path) }
    }

    /// nil when done, else what went wrong (for the Settings row).
    static func install() -> String? {
        let launchers = bundled
        guard !launchers.isEmpty else { return "Run the installed Telun app to add them." }
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for launcher in launchers {
                let target = destination.appendingPathComponent(launcher.lastPathComponent)
                if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.copyItem(at: launcher, to: target)
            }
            NSWorkspace.shared.activateFileViewerSelecting(launchers.map { destination.appendingPathComponent($0.lastPathComponent) })
            return nil
        } catch {
            return "Could not add them: \(error.localizedDescription)"
        }
    }
}
