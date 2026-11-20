import AppKit
import Combine
import SwiftUI

/// File drop targets (POC, Labs): drag a file anywhere on the Mac and drop it on a small black circle
/// in a screen corner (or on the notch) to send it to a phone. Nothing shows until a file drag starts.

/// Which devices a dropped file can go to: connected over Wi-Fi (files need the TCP session) and
/// offering "Send Files". Never the routed device by default; the user picks the circle.
enum FileDropTargets {
    static func eligible(_ state: AppState) -> [DeviceState] {
        state.connectedDevices.filter { !$0.item.bluetoothOnly && $0.commands.contains(.sendFiles) }
    }

    /// The notch has one target: the selected device when it can take files, else the only one.
    static func notchTarget(_ state: AppState, selectedDeviceID: String?) -> DeviceState? {
        let devices = eligible(state)
        if let selected = devices.first(where: { $0.id == selectedDeviceID }) { return selected }
        return devices.count == 1 ? devices[0] : nil
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }
}

enum DropCorner: String, CaseIterable {
    case off, bottomLeft, bottomRight

    var title: String {
        switch self {
        case .off: "Off"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        }
    }

    /// Circles stack up from the corner, 12 pt in from the visible frame (clear of the Dock and of
    /// the exact corner, where Hot Corners live).
    func frame(index: Int, in visible: CGRect, size: CGFloat) -> CGRect {
        let inset: CGFloat = 12, gap: CGFloat = 10
        let y = visible.minY + inset + CGFloat(index) * (size + gap)
        let x = self == .bottomLeft ? visible.minX + inset : visible.maxX - inset - size
        return CGRect(x: x, y: y, width: size, height: size)
    }
}

/// Notices a file drag anywhere on the Mac without any permission: on a mouse-down it watches the
/// drag pasteboard (a timer runs only while the button is held); a new change carrying file URLs
/// means a file drag started. Ends on mouse-up.
@MainActor
final class FileDragWatcher: ObservableObject {
    @Published private(set) var draggingFiles = false
    private var monitors: [Any] = []
    private var poll: Timer?
    private var startCount = 0

    init() {
        let down: (NSEvent) -> Void = { [weak self] _ in Task { @MainActor in self?.mouseDown() } }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: down) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { down($0); return $0 }) { monitors.append(local) }
    }

    private func mouseDown() {
        startCount = NSPasteboard(name: .drag).changeCount
        poll?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in Task { @MainActor in self?.check() } }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    private func check() {
        guard NSEvent.pressedMouseButtons & 1 == 1 else {
            poll?.invalidate()
            poll = nil
            // Let the drop land before the targets go away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.draggingFiles = false }
            return
        }
        guard !draggingFiles else { return }
        let pasteboard = NSPasteboard(name: .drag)
        if pasteboard.changeCount != startCount, pasteboard.types?.contains(.fileURL) == true {
            draggingFiles = true
        }
    }
}

/// The corner circles: one per eligible device, shown only during a file drag.
@MainActor
final class CornerDropController {
    private let settings: BridgeySettings
    private let appState: AppStateStore
    private let actions: AppActions
    private let watcher: FileDragWatcher
    private var panels: [CornerDropPanel] = []
    private var cancellables: Set<AnyCancellable> = []

    init(settings: BridgeySettings, appState: AppStateStore, actions: AppActions, watcher: FileDragWatcher) {
        self.settings = settings
        self.appState = appState
        self.actions = actions
        self.watcher = watcher
        watcher.$draggingFiles
            .removeDuplicates()
            .sink { [weak self] dragging in Task { @MainActor in self?.update(dragging) } }
            .store(in: &cancellables)
    }

    private func update(_ dragging: Bool) {
        panels.forEach { $0.close() }
        panels = []
        let corner = DropCorner(rawValue: settings.fileDropCorner) ?? .off
        guard dragging, corner != .off, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let devices = FileDropTargets.eligible(appState.state)
        let size: CGFloat = 56
        for (index, device) in devices.enumerated() {
            let frame = corner.frame(index: index, in: screen.visibleFrame, size: size)
            let panel = CornerDropPanel(frame: frame, device: device) { [weak self] urls in
                self?.actions.sendFiles(urls, to: device.id)
            }
            panel.orderFrontRegardless()
            panels.append(panel)
        }
    }
}

/// A small black circle that takes a file drop; it grows and names the device while a file is over it.
final class CornerDropPanel: NSPanel {
    init(frame: CGRect, device: DeviceState, send: @escaping ([URL]) -> Void) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        Ink.darkWindow(self)
        contentView = CornerDropView(frame: CGRect(origin: .zero, size: frame.size), name: device.item.name, send: send)
    }
}

private final class CornerDropView: NSView {
    private let name: String
    private let send: ([URL]) -> Void
    private let circle = CAShapeLayer()
    private let mark = CAShapeLayer()
    private var hot = false { didSet { redraw() } }

    init(frame: CGRect, name: String, send: @escaping ([URL]) -> Void) {
        self.name = name
        self.send = send
        super.init(frame: frame)
        wantsLayer = true
        circle.fillColor = NSColor.black.cgColor
        circle.strokeColor = NSColor(white: 1, alpha: 0.25).cgColor
        circle.lineWidth = 1
        circle.shadowOpacity = 0.4
        circle.shadowRadius = 8
        circle.shadowOffset = CGSize(width: 0, height: -2)
        mark.fillColor = nil
        mark.strokeColor = Ink.Token.filament.tone.nsColor.cgColor
        mark.lineWidth = 2
        mark.lineCap = .round
        layer?.addSublayer(circle)
        layer?.addSublayer(mark)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Drop files to send them to \(name)")
        toolTip = "Send to \(name)"
        redraw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func redraw() {
        let inset: CGFloat = hot ? 0 : 6
        circle.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        circle.strokeColor = (hot ? Ink.Token.filament.tone.nsColor : NSColor(white: 1, alpha: 0.25)).cgColor
        // The Thread mark, small, in the middle.
        let k = bounds.width * 0.5
        var transform = CGAffineTransform(translationX: (bounds.width - k) / 2, y: (bounds.height + k) / 2 - k * 0.05).scaledBy(x: 1, y: -1)
        mark.path = TelunMark.path(in: k).copy(using: &transform)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !FileDropTargets.fileURLs(from: sender.draggingPasteboard).isEmpty else { return [] }
        hot = true
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: "Send to \(name)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = FileDropTargets.fileURLs(from: sender.draggingPasteboard)
        hot = false
        guard !urls.isEmpty else { return false }
        send(urls)
        return true
    }
}
