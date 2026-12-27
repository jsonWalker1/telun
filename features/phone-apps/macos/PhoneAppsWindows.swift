import AppKit
import Combine
import SwiftUI

/// A phone the Phone and Messages windows can show (ux 2026-11-24).
struct PhoneAppsChoice: Equatable {
    let deviceID: String
    let name: String
    let connected: Bool
}

/// The Phone and Messages windows: phone-shaped, one of each, reopened where they were.
@MainActor
final class PhoneAppsWindows {
    private let store: PhoneAppsStore
    private let calendar: CalendarAvailability
    private let actions: () -> PhoneAppsActions
    let navigation = MessagesNavigation()
    private var phone: NSWindow?
    private var messages: NSWindow?
    /// The toolbar's phone menu: only with two or more phones (one phone: nothing to choose).
    var choices: () -> [PhoneAppsChoice] = { [] }
    var choose: (String) -> Void = { _ in }
    private var pickers: [ObjectIdentifier: PhoneAppsPicker] = [:]
    private var cancellables: Set<AnyCancellable> = []

    init(store: PhoneAppsStore, calendar: CalendarAvailability, actions: @escaping () -> PhoneAppsActions) {
        self.store = store
        self.calendar = calendar
        self.actions = actions
        // The subtitle names the phone shown, on every switch (the Phone view adds your next meeting).
        store.$phoneName.removeDuplicates().sink { [weak self] name in
            self?.messages?.subtitle = name
            self?.phone?.subtitle = name
        }.store(in: &cancellables)
    }

    var anyVisible: Bool { [phone, messages].contains { $0?.isVisible == true && $0?.isMiniaturized == false } }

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
        let picker = pickers[ObjectIdentifier(window)] ?? {
            let made = PhoneAppsPicker(store: store, choices: { [weak self] in self?.choices() ?? [] },
                                       choose: { [weak self] in self?.choose($0) })
            pickers[ObjectIdentifier(window)] = made
            return made
        }()
        picker.attach(to: window, shown: choices().count >= 2)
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
                Notification.Name("dev.telun.mac.phoneApps.windowClosed"), object: name, userInfo: nil, deliverImmediately: true)
        }
        return window
    }
}

/// The "Phone" toolbar menu: this Mac's paired phones, a check on the one shown. Another phone
/// cannot be chosen while a text is on its way (its answer would be lost).
@MainActor
final class PhoneAppsPicker: NSObject, NSToolbarDelegate, NSMenuDelegate {
    private static let item = NSToolbarItem.Identifier("dev.telun.phoneApps.phone")
    private let store: PhoneAppsStore
    private let choices: () -> [PhoneAppsChoice]
    private let choose: (String) -> Void
    private let menu = NSMenu()

    init(store: PhoneAppsStore, choices: @escaping () -> [PhoneAppsChoice], choose: @escaping (String) -> Void) {
        self.store = store
        self.choices = choices
        self.choose = choose
        super.init()
        menu.delegate = self
    }

    func attach(to window: NSWindow, shown: Bool) {
        guard shown else { window.toolbar = nil; return }
        guard window.toolbar == nil else { return }
        let toolbar = NSToolbar(identifier: "dev.telun.phoneApps.\(window.title)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.item] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.item] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.item else { return nil }
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = "Phone"
        item.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: "Phone")
        item.menu = menu
        item.toolTip = "Choose the phone"
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // TLN-0021: the toolbar's menu is a pull-down, which shows its first item only as the button,
        // never in the list - that hid the first phone (the connected one first in the order), so the
        // windows could not switch back to it. This first item is that placeholder.
        menu.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: ""))
        let sending = store.isSending
        for choice in choices() {
            let title = choice.connected ? choice.name : "\(choice.name) — Not connected"
            let entry = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = choice.deviceID
            let current = choice.deviceID == store.boundPhone
            entry.state = current ? .on : .off
            entry.isEnabled = current || !sending
            if sending && !current { entry.toolTip = "Wait until the text is sent." }
            menu.addItem(entry)
        }
        menu.autoenablesItems = false
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, id != store.boundPhone else { return }
        choose(id)
    }
}

/// `telun://phone` and `telun://messages[?to=<number>]`: what the Telun Phone and Telun Messages
/// launchers (or a link) ask for. Only a window opens; nothing is read or sent because of a link.
enum TelunAppLink: Equatable {
    case phone
    case messages(to: String?)
    /// PROD-57: Control Center (telun://mode?toggle=bluetooth_only|connection), for the routed phone.
    case toggleBluetoothOnly, toggleConnection

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "telun" else { return nil }
        switch url.host?.lowercased() {
        case "phone": self = .phone
        case "messages":
            let to = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "to" }?.value
            self = .messages(to: to.flatMap(normalizedPhoneNumber))
        case "mode":
            switch URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "toggle" })?.value {
            case "bluetooth_only": self = .toggleBluetoothOnly
            case "connection": self = .toggleConnection
            default: return nil
            }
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
