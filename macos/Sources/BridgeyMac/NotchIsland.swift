import AppKit
import Combine
import Quartz
import SwiftUI

/// Window levels around the notch: the island above the menu bar, and a dialog Telun opens from
/// it (TLN-0005) above the island, so the island's frame never covers the dialog's buttons.
enum NotchLevels {
    static let island = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
    static let aboveNotch = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
}

/// TLN-0025: macOS Quick Look for received files, opened from the notch with Space: the system's
/// own large preview (zoom, ←/→ through the same files, Space or Esc closes), above the island.
@MainActor
final class NotchQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = NotchQuickLook()
    private var urls: [URL] = []
    private var closeObserver: NSObjectProtocol?
    private var sharingBefore: NSWindow.SharingType?
    /// Called with the file Quick Look ended on (←/→ may have moved it), when it closes.
    private var onClose: ((URL) -> Void)?
    /// While true, the notch panel takes Quick Look's controller role (QLPreviewPanelController).
    private(set) var active = false

    func show(_ urls: [URL], at index: Int, onClose: @escaping (URL) -> Void) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        self.onClose = onClose
        active = true
        attach(panel)
        panel.reloadData()
        panel.currentPreviewItemIndex = min(max(0, index), urls.count - 1)
        // ux 2026-11-29 (privacy): kept out of screen recording and sharing, as the in-notch preview.
        if sharingBefore == nil { sharingBefore = panel.sharingType }
        panel.sharingType = .none
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closed(panel) }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.level = NotchLevels.aboveNotch // the open overview must not cover its top
    }

    /// The controller protocol's begin (and the direct path): this is the panel's data source.
    func attach(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    private func closed(_ panel: QLPreviewPanel) {
        let index = panel.currentPreviewItemIndex
        if let sharingBefore { panel.sharingType = sharingBefore }
        sharingBefore = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        active = false
        let ended = urls.indices.contains(index) ? urls[index] : nil
        let done = onClose
        onClose = nil
        if let ended { done?(ended) }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] as NSURL : nil }
    }
}

/// TLN-0022: a Telun dialog opened from a notification (the click choice, the Mac app picker). The
/// island closes and steps aside while one is up - an open panel ignores the level it is given, and
/// the open overview above it took its clicks - and comes back when the last one ends.
@MainActor
enum NotchModal {
    static let began = Notification.Name("dev.bridgey.notch.modalBegan")
    static let ended = Notification.Name("dev.bridgey.notch.modalEnded")

    static func run<T>(_ body: () -> T) -> T {
        NotificationCenter.default.post(name: began, object: nil)
        defer { NotificationCenter.default.post(name: ended, object: nil) }
        return body()
    }

    /// Every Telun alert goes through here: shown above the island with the island out of its way. A plain
    /// `runModal()` leaves the island (a higher window level than an alert) over the buttons, so clicks land on it,
    /// nothing reacts and the Mac beeps (the keyboard still works).
    @MainActor static func runAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = NotchLevels.aboveNotch
        return run { alert.runModal() }
    }
}

/// Notch island, step N0 (docs/reskin.md §4.1): one borderless, non-activating panel at the top of
/// the screen with a notch. It draws one black shape continuous with the hardware notch and animates
/// it with springs; at rest nothing runs. Opt-in (General › Notch island (beta)), default off; other
/// screens keep the menu bar panel only.
@MainActor
final class NotchIslandController {
    private let settings: BridgeySettings
    private let appState: AppStateStore
    private let selection: DeviceSelection
    private let actions: AppActions
    private let onOpenSettings: (SettingsTab?) -> Void
    private let dragWatcher: FileDragWatcher
    private let mediaRemote: MediaRemoteController
    private var panels: [NotchPanel] = []
    /// The first panel (the notched screen when there is one): the debug demos play there.
    private var panel: NotchPanel? { panels.first }
    /// What the current panel was built for; a screen change with the same notch keeps the panel.
    private var builtFor: [Built] = []
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []

    init(settings: BridgeySettings, appState: AppStateStore, selection: DeviceSelection, actions: AppActions,
         dragWatcher: FileDragWatcher, mediaRemote: MediaRemoteController, onOpenSettings: @escaping (SettingsTab?) -> Void) {
        self.dragWatcher = dragWatcher
        self.mediaRemote = mediaRemote
        self.settings = settings
        self.appState = appState
        self.selection = selection
        self.actions = actions
        self.onOpenSettings = onOpenSettings
        settings.$notchIslandEnabled
            .combineLatest(settings.$notchIslandOnAllDisplays)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }
            .store(in: &cancellables)
        // A file drag anywhere: the island turns into a drop target ("Drop to send").
        dragWatcher.$draggingFiles
            .removeDuplicates()
            .sink { [weak self] dragging in Task { @MainActor in self?.fileDrag(dragging) } }
            .store(in: &cancellables)
        appState.$state
            .sink { [weak self] state in Task { @MainActor in self?.stateChanged(state) } }
            .store(in: &cancellables)
        // N5: the phone's music, while it plays (and the switch is on).
        mediaRemote.$state
            .combineLatest(settings.$notchShowsMusic)
            .sink { [weak self] media, shows in Task { @MainActor in self?.mediaChanged(media, shows: shows) } }
            .store(in: &cancellables)
        // R1: entering or leaving a full-screen Space moves the call between the notch and the overlay.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.onCallSurfaceChanged?() } })
        #if DEBUG
        // A silent demo of the call states, for checking the notch without a real call:
        // `notifyutil`-style post of "dev.bridgey.notch.demo" (debug builds only, UI only).
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.bridgey.notch.demo"), object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.runCallDemo() } })
        // The whole show in a loop (moments, a received file, the overview, a call); posting it again
        // stops it: "dev.bridgey.notch.showcase".
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.bridgey.notch.showcase"), object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.toggleShowcase() } })
        #endif
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.rebuild() } })
        // TLN-0022: out of the way of a Telun dialog, back when the last one ends. Synchronous: the
        // dialog's modal loop starts right after the post.
        observers.append(NotificationCenter.default.addObserver(forName: NotchModal.began, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.modalChanged(+1) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NotchModal.ended, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.modalChanged(-1) }
        })
    }

    private var modalDepth = 0

    private func modalChanged(_ delta: Int) {
        let before = modalDepth
        modalDepth = max(0, modalDepth + delta)
        if before == 0, modalDepth > 0 {
            panels.forEach { $0.collapse(); $0.orderOut(nil) }
        } else if before > 0, modalDepth == 0 {
            panels.forEach { $0.orderFrontRegardless() }
        }
    }

    /// One panel per screen while the setting is on: the real notch where there is one, and (with
    /// "Also on displays without a notch") a virtual one on every other screen. Notched first.
    private func rebuild() {
        var targets: [(screen: NSScreen, notch: NotchGeometry)] = []
        if settings.notchIslandEnabled {
            for screen in NSScreen.screens {
                if let notch = NotchGeometry.make(screenFrame: screen.frame, topLeftArea: screen.auxiliaryTopLeftArea,
                                                  topRightArea: screen.auxiliaryTopRightArea, topInset: screen.safeAreaInsets.top) {
                    targets.insert((screen, notch), at: 0)
                } else if settings.notchIslandOnAllDisplays {
                    targets.append((screen, .virtual(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)))
                }
            }
        }
        let wanted = targets.map { Built(frame: $0.screen.frame, notch: $0.notch) }
        if wanted == builtFor, panels.count == wanted.count { return }
        panels.forEach { $0.tearDown() }
        panels = []
        builtFor = []
        for target in targets {
            panels.append(makePanel(screen: target.screen, notch: target.notch))
        }
        builtFor = wanted
        onCallSurfaceChanged?()
    }

    private func mediaChanged(_ media: MediaRemoteState, shows: Bool) {
        let content: NotchCompactContent? = shows && media.hasSession && media.playing
            ? .media(artwork: media.artwork, title: media.title ?? media.appLabel ?? "music",
                     appIcon: Self.macAppIcon(package: media.packageName, label: media.appLabel)) : nil
        lastMedia = content
        for panel in panels { panel.setMedia(content) }
    }

    private var lastMedia: NotchCompactContent?

    /// The Mac's own icon of the phone's player app, when the Mac has that app (Spotify on both, or
    /// an app of the same name in /Applications); nil otherwise (the artwork shows instead).
    private static var appIcons: [String: NSImage?] = [:]

    static func macAppIcon(package: String?, label: String?) -> NSImage? {
        let cacheKey = "\(package ?? "")|\(label ?? "")"
        if let cached = appIcons[cacheKey] { return cached }
        let icon = lookUpMacAppIcon(package: package, label: label)
        appIcons[cacheKey] = icon
        return icon
    }

    private static func lookUpMacAppIcon(package: String?, label: String?) -> NSImage? {
        let known = ["com.spotify.music": "com.spotify.client", "com.google.android.youtube": "com.google.Chrome.app.youtube",
                     "com.apple.android.music": "com.apple.Music", "com.amazon.mp3": "com.amazon.music",
                     "deezer.android.app": "com.deezer.deezer-desktop", "com.aspiro.tidal": "com.tidal.desktop"]
        if let bundle = package.flatMap({ known[$0] }), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        guard let label, !label.isEmpty, !label.contains("/") else { return nil }
        for folder in ["/Applications", "/System/Applications"] {
            let path = "\(folder)/\(label).app"
            if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
        }
        return nil
    }

    private func fileDrag(_ dragging: Bool) {
        let target = FileDropTargets.notchTarget(appState.state, selectedDeviceID: selection.selectedDeviceID)
        for panel in panels { panel.fileDrag(dragging, targetName: target?.item.name) }
    }

    private func dropFiles(_ urls: [URL]) -> Bool {
        guard let target = FileDropTargets.notchTarget(appState.state, selectedDeviceID: selection.selectedDeviceID) else { return false }
        actions.sendFiles(urls, to: target.id)
        return true
    }

    private struct Built: Equatable {
        let frame: CGRect
        let notch: NotchGeometry
    }

    private func makePanel(screen: NSScreen, notch: NotchGeometry) -> NotchPanel {
        let spec = NotchState.overview.spec
        let size = CGSize(width: spec.width * notch.width, height: spec.height * notch.height)
        let model = NotchOverviewModel()
        let created = NotchPanel(screen: screen, notch: notch, overview: model)
        let view = NotchOverviewView(
            model: model, appState: appState, selection: selection, settings: settings, mediaRemote: mediaRemote,
            notch: notch, size: size, actions: actions,
            onClose: { [weak created] in created?.collapse() },
            onOpenSettings: onOpenSettings,
            onHeight: { [weak created] height in created?.setOverviewHeight(height) }
        )
        created.setOverview(NSHostingView(rootView: view), size: size)
        created.setCallContent(actions: actions)
        created.onFileDrop = { [weak self] urls in self?.dropFiles(urls) ?? false }
        created.setMedia(lastMedia)
        created.setCallCalendar(theirs: callCalendar.theirs, mine: callCalendar.mine)
        created.setUnread(unread)
        created.setAttention(attentionLine)
        created.onOverviewOpened = { [weak self] in self?.markStackSeen() }
        if let lastState { created.update(events: [], state: lastState, timing: callTiming) }
        created.orderFrontRegardless()
        return created
    }

    /// N2: the short moments come from what changed between two states.
    private var lastState: AppState?

    private var demoRunning = false
    private var callTiming = NotchCallTiming()
    /// PROD-13: the call card's Calendar lines (set by the app; nil: none).
    var callCalendarNotes: ((RemoteCallStatus) -> (theirs: String?, mine: String?))?
    /// Read once per call and phase (Calendar is not queried on every state change).
    private var callCalendarKey: String?
    private var callCalendar: (theirs: String?, mine: String?) = (nil, nil)

    /// TLS-30: the collapsed line while a device said it forgot this Mac.
    private var attentionLine: String?

    private func refreshAttention(_ state: AppState) {
        let line = DeviceBand.attentionLine(state.attentionDevices.map(\.item))
        guard line != attentionLine else { return }
        attentionLine = line
        for panel in panels { panel.setAttention(line) }
    }

    /// PROD-10 unread dot: each message (and each repost of it) counts until an overview opens.
    private var seenStack: Set<String> = []
    private var unread = false

    private static func stackKeys(_ stack: NotificationStack) -> Set<String> {
        Set(stack.items.map { "\($0.id)|\($0.postedAt.timeIntervalSince1970)" })
    }

    private func refreshUnread(_ stack: NotificationStack) {
        let now = !Self.stackKeys(stack).isSubset(of: seenStack)
        guard now != unread else { return }
        unread = now
        for panel in panels { panel.setUnread(now) }
    }

    private func markStackSeen() {
        seenStack = lastState.map { Self.stackKeys($0.notificationStack) } ?? []
        refreshUnread(lastState?.notificationStack ?? NotificationStack())
    }

    /// QA D4: "In 10 min" must not outlive the minute; read again every minute while a call lasts.
    private var callCalendarTimer: Timer?

    private func refreshCallCalendar(_ call: RemoteCallStatus?) {
        // The minute is part of the key; the timer re-reads the last state while the call lasts.
        let minute = Int(Date().timeIntervalSince1970 / 60)
        let key = call.map { "\($0.deviceID)|\($0.notificationID)|\(NotchCall.phase($0))|\(minute)" }
        if call == nil { callCalendarTimer?.invalidate(); callCalendarTimer = nil }
        else if callCalendarTimer == nil {
            callCalendarTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshCallCalendar(self?.lastState?.remoteCall) }
            }
        }
        guard key != callCalendarKey else { return }
        callCalendarKey = key
        callCalendar = call.flatMap { callCalendarNotes?($0) } ?? (nil, nil)
        for panel in panels { panel.setCallCalendar(theirs: callCalendar.theirs, mine: callCalendar.mine) }
    }
    /// R1: who shows the call (notch or overlay) changed: the core re-decides (Calls.refreshCallSurface).
    var onCallSurfaceChanged: (() -> Void)?

    private func stateChanged(_ state: AppState) {
        if demoRunning {
            // A real call ends the demo at once.
            guard state.remoteCall != nil else { return }
            demoRunning = false
            #if DEBUG
            showcaseRunning = false
            #endif
        }
        let events = NotchEvents.diff(from: lastState, to: state)
        lastState = state
        let announce = callTiming.observe(state.remoteCall, now: Date())
        refreshCallCalendar(state.remoteCall)
        refreshUnread(state.notificationStack)
        refreshAttention(state)
        for panel in panels { panel.update(events: events, state: state, timing: callTiming, announceRinging: announce) }
    }

    /// N3: the notch shows calls instead of the call overlay while it is on screen (not in a
    /// full-screen Space, where the overlay keeps working).
    var showsCalls: Bool { panels.contains { $0.isOnActiveSpace } }

    #if DEBUG
    /// Ringing → answered → expanded → ended, on made-up states; the core and the phone see nothing
    /// (the buttons reach AppActions, which ignore them without a real call).
    private func runCallDemo() {
        // Never over a real call: the demo's buttons do nothing, but it would hide the call.
        guard let panel, !demoRunning, lastState?.remoteCall == nil else { return }
        demoRunning = true
        let base = lastState ?? AppState()
        let deviceID = base.connectedDevices.first?.id ?? "demo"
        func call(_ type: String, _ actions: [String]) -> AppState {
            var state = base
            state.remoteCall = RemoteCallStatus(notificationID: "demo", deviceID: deviceID, applicationName: "Phone",
                                                caller: "Jana Nováková", detail: "mobile", type: type,
                                                actions: actions.map { RemoteCallAction(id: $0, title: $0) }, source: .notification)
            return state
        }
        var ended = base
        ended.finishedCall = FinishedRemoteCall(identity: "demo", caller: "Jana Nováková", applicationName: "Phone", outcome: .ended)
        let steps: [(TimeInterval, () -> Void)] = [
            (0, { [weak self] in
                guard self?.demoRunning == true else { return }
                panel.update(events: [], state: call("incoming", ["Decline", "Answer"]),
                             timing: NotchCallTiming(identity: "demo", ringingSince: Date()), demo: true)
            }),
            (5, { [weak self] in
                guard self?.demoRunning == true else { return }
                panel.update(events: [], state: call("ongoing", ["Speaker", "Hang up"]),
                             timing: NotchCallTiming(identity: "demo", activeSince: Date()), demo: true)
            }),
            (9, { [weak self] in
                guard self?.demoRunning == true else { return }
                panel.collapse(); panel.expandForDemo()
            }),
            (14, { [weak self] in
                guard self?.demoRunning == true else { return }
                panel.collapse(); panel.update(events: NotchEvents.diff(from: base, to: ended), state: ended, demo: true)
            }),
            (17, { [weak self] in
                guard let self, demoRunning else { return }
                demoRunning = false
                panel.update(events: [], state: lastState ?? base, timing: callTiming)
            }),
        ]
        for (delay, step) in steps {
            nonisolated(unsafe) let step = step   // created and run on the main thread
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { step() }
        }
    }
    #endif

    #if DEBUG
    /// Bumped to cancel the steps of a running showcase.
    private var showcaseGeneration = 0
    private var showcaseRunning = false

    private func toggleShowcase() {
        showcaseGeneration += 1
        if showcaseRunning {
            showcaseRunning = false
            demoRunning = false
            panel?.collapse()
            if let lastState { panel?.update(events: [], state: lastState, timing: callTiming) }
            return
        }
        guard panel != nil, !demoRunning, lastState?.remoteCall == nil else { return }
        showcaseRunning = true
        demoRunning = true
        runShowcaseRound(showcaseGeneration)
    }

    /// One round, then the next; only UI states, the core and the phone see nothing.
    private func runShowcaseRound(_ generation: Int) {
        guard let panel else { return }
        let base = lastState ?? AppState()
        let device = base.connectedDevices.first?.item.name ?? "Galaxy S23"
        let deviceID = base.connectedDevices.first?.id ?? "demo"
        func transfer(_ percent: Int) -> AppState {
            var state = base
            state.activeTransfer = TransferSummary(id: "demo-file", name: "Trip-photos.zip", peerName: device, outgoing: false, percent: percent)
            return state
        }
        func call(_ type: String, _ actions: [String]) -> AppState {
            var state = base
            state.remoteCall = RemoteCallStatus(notificationID: "demo", deviceID: deviceID, applicationName: "Phone",
                                                caller: "Jana Nováková", detail: "mobile", type: type,
                                                actions: actions.map { RemoteCallAction(id: $0, title: $0) }, source: .notification)
            return state
        }
        var steps: [(TimeInterval, () -> Void)] = [
            (0.5, { panel.update(events: [.arrive(name: device, battery: 78)], state: base, demo: true) }),
            (3.0, { panel.update(events: [.clipboard(from: device)], state: base, demo: true) }),
            (5.0, { panel.update(events: [.message(app: "WhatsApp", sender: "Jana Nováková")], state: base, demo: true) }),
        ]
        steps.append((7.6, { panel.endMomentForDemo() }))
        for (index, percent) in stride(from: 0, through: 100, by: 10).enumerated() {
            steps.append((7.8 + Double(index) * 0.35, { panel.update(events: [], state: transfer(percent), demo: true) }))
        }
        steps += [
            (12.0, { panel.update(events: [.finished(outgoing: false, name: "Trip-photos.zip", peer: device)], state: base, demo: true) }),
            (14.0, { panel.expandForDemo() }),
            (18.0, { panel.collapse() }),
            (19.0, { panel.update(events: [], state: call("incoming", ["Decline", "Answer"]),
                                  timing: NotchCallTiming(identity: "demo", ringingSince: Date()), demo: true) }),
            (23.5, { panel.update(events: [], state: call("ongoing", ["Speaker", "Hang up"]),
                                  timing: NotchCallTiming(identity: "demo", activeSince: Date()), demo: true) }),
            (26.0, { panel.expandForDemo() }),
            (30.0, {
                panel.collapse()
                var ended = base
                ended.finishedCall = FinishedRemoteCall(identity: "demo-\(generation)-\(Date().timeIntervalSince1970)", caller: "Jana Nováková",
                                                        applicationName: "Phone", outcome: .ended)
                panel.update(events: NotchEvents.diff(from: base, to: ended), state: base, demo: true)
            }),
            (33.0, { [weak self] in self?.runShowcaseRound(generation) }),
        ]
        for (delay, step) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, showcaseRunning, showcaseGeneration == generation, demoRunning else { return }
                step()
            }
        }
    }
    #endif

    private static func notchedScreen() -> (screen: NSScreen, notch: NotchGeometry)? {
        for screen in NSScreen.screens {
            if let notch = NotchGeometry.make(
                screenFrame: screen.frame,
                topLeftArea: screen.auxiliaryTopLeftArea,
                topRightArea: screen.auxiliaryTopRightArea,
                topInset: screen.safeAreaInsets.top
            ) { return (screen, notch) }
        }
        return nil
    }
}

/// The window: large enough for the biggest state, transparent, and click-through everywhere outside
/// the current shape (mouse events are taken only while the pointer is over the shape).
final class NotchPanel: NSPanel {
    private let island: NotchIslandView
    private let overviewModel: NotchOverviewModel
    private var overviewHost: NSView?
    private let notch: NotchGeometry
    private let compactModel = NotchCompactModel()
    private var previewSink: AnyCancellable?
    private var lastLatch: Date?
    private let callModel = NotchCallModel()
    private var callHost: NSView?
    private var transientContent: NotchCompactContent?
    private var transferContent: NotchCompactContent?
    private var transientWork: DispatchWorkItem?
    private var dropContent: NotchCompactContent?
    private var mediaContent: NotchCompactContent?

    /// PROD-10: the overview was opened here (the stack counts as seen).
    var onOverviewOpened: (() -> Void)?
    func setUnread(_ unread: Bool) {
        island.setUnread(unread)
        if compactModel.unread != unread { compactModel.unread = unread }
    }

    /// TLS-30: the collapsed "<device> forgot this Mac" line (nil: none).
    private var attentionLine: String?
    func setAttention(_ line: String?) {
        guard line != attentionLine else { return }
        attentionLine = line
        island.setAttention(line != nil)
        refreshCompact()
    }

    func setCallCalendar(theirs: String?, mine: String?) {
        if callModel.calendarTheirs != theirs { callModel.calendarTheirs = theirs }
        if callModel.calendarMine != mine { callModel.calendarMine = mine }
    }

    func setMedia(_ content: NotchCompactContent?) {
        guard content != mediaContent else { return }
        mediaContent = content
        island.setMediaPlaying(content != nil)
        refreshCompact()
    }
    var onFileDrop: (([URL]) -> Bool)? {
        get { island.onFileDrop }
        set { island.onFileDrop = newValue }
    }
    /// While the clipboard moment shows: ends it early when anything else is copied.
    private var pasteboardWatch: Timer?
    private var monitors: [Any] = []
    private var escapeMonitor: Any?

    init(screen: NSScreen, notch: NotchGeometry, overview: NotchOverviewModel) {
        overviewModel = overview
        self.notch = notch
        let widest = NotchState.largest.map { $0.spec.width * notch.width }.max() ?? notch.width
        let tallest = NotchState.largest.map { $0.spec.height * notch.height }.max() ?? notch.height
        let size = CGSize(width: ceil(widest + 2 * NotchOutline.maxFillet + 8), height: ceil(tallest + 8))
        let frame = CGRect(x: notch.centerX - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
        island = NotchIslandView(frame: CGRect(origin: .zero, size: size), notch: notch)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        Ink.darkWindow(self)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        // Above the menu bar; without fullScreenAuxiliary it does not appear in full-screen Spaces.
        level = NotchLevels.island
        // TLN-0010 (UX 2026-11-26): full-screen apps too. They are laid out below the notch, so the
        // island shows its moments on the black band instead of a Notification Center banner.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        contentView = island
        let compactWidth = NotchState.ringing.spec.width * notch.width
        let compactHeight = NotchState.drop.spec.height * notch.height
        let compact = NotchPassthroughHostingView(rootView: NotchCompactView(model: compactModel, notch: notch, maxWidth: compactWidth,
                                                                              maxHeight: compactHeight))
        compact.frame = CGRect(x: island.bounds.midX - compactWidth / 2, y: 0, width: compactWidth, height: compactHeight)
        // Only the "Received" wing (file icon + word) takes the mouse, so the file can be dragged out.
        compact.interactiveRect = { [weak self, weak compact] in
            guard let self, let compact, self.compactModel.receivedFile != nil,
                  case .finished(false, _, _) = self.compactModel.content else { return nil }
            let shapeLeft = (compactWidth - self.compactModel.width) / 2
            let wing = max(0, (self.compactModel.width - notch.width) / 2 - 20)
            let y = compact.isFlipped ? 0 : compact.bounds.height - notch.height
            return CGRect(x: shapeLeft, y: y, width: 12 + wing, height: notch.height)
        }
        compactModel.onOpen = { [weak self] in self?.island.expand() }
        overviewModel.onQuickLook = { [weak self] urls, index in
            NotchQuickLook.shared.show(urls, at: index) { ended in
                // ux 2026-11-29: back in the notch, on the file Quick Look ended on.
                guard let self, self.overviewModel.isOpen else { return }
                if self.overviewModel.batch != nil { self.overviewModel.current = ended } else { self.overviewModel.hoveredURL = ended }
                self.makeKey()
                self.makeFirstResponder(self.island)
            }
        }
        island.onKey = { [weak self] code, modifiers in
            guard let self, overviewModel.isOpen else { return false }
            return overviewModel.handleKey(code, modifiers: modifiers)
        }
        // A previewed file is the user's: keep the notch out of screen recordings and sharing meanwhile.
        previewSink = overviewModel.$previewURL.combineLatest(overviewModel.$batch).sink { [weak self] url, batch in
            self?.sharingType = url == nil && batch == nil ? .readOnly : .none
        }
        island.addSubview(compact)
        island.onStateChange = { [weak self] _ in self?.refreshCompact() }
        island.onExpand = { [weak self] in
            guard let self else { return }
            makeKey()
            makeFirstResponder(island)
            // Esc also from elsewhere while the overview is open (fires only with Accessibility granted).
            escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { self?.island.collapse() }
            }
        }
        island.onCollapse = { [weak self] in
            guard let self else { return }
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            giveBackKeyboard()
        }

        let move: (NSEvent) -> Void = { [weak self] _ in self?.pointerMoved() }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: move) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { move($0); return $0 }) {
            monitors.append(local)
        }
        // A click anywhere else closes the overview; the pointer may have jumped without a move event.
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.island.collapse()
            self?.pointerMoved()
        }) {
            monitors.append(outside)
        }
        // Clicks in Bridgey's own windows (menu bar panel, Settings) close it too.
        if let ownWindows = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            // TLN-0025 (ux 2026-11-29): Quick Look opened from here is part of it, not "elsewhere".
            if let self, event.window !== self, !(event.window is QLPreviewPanel) { island.collapse() }
            return event
        }) {
            monitors.append(ownWindows)
        }
    }

    override var canBecomeKey: Bool { true }

    // TLN-0025 (ux 2026-11-29): Quick Look's controller while it shows the notch's files, so it keeps
    // its data source when the key window changes (QLPreviewPanelController).
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { NotchQuickLook.shared.active }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { NotchQuickLook.shared.attach(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    /// The overview's content sits in the overview rect, top-centred; hidden while closed so it never
    /// takes a click meant for the compact shape.
    func setOverview(_ host: NSView, size: CGSize) {
        host.frame = CGRect(x: island.bounds.midX - size.width / 2, y: 0, width: size.width, height: size.height)
        host.isHidden = true
        island.addSubview(host)
        overviewHost = host
    }

    func collapse() { island.collapse() }

    #if DEBUG
    func expandForDemo() { island.expand() }
    /// The clipboard moment stays a minute; the showcase moves on after a few seconds.
    func endMomentForDemo() { endTransient() }
    #endif

    /// N3: the call's content, interactive (Decline / Accept / the expanded call's actions).
    func setCallContent(actions: AppActions) {
        let spec = NotchState.callExpanded.spec
        let size = CGSize(width: max(spec.width, NotchState.ringing.spec.width) * notch.width, height: spec.height * notch.height)
        let host = NSHostingView(rootView: NotchCallView(model: callModel, notch: notch, size: size, actions: actions,
                                                         onExpand: { [weak self] in self?.island.expand() },
                                                         onExpandedHeight: { [weak self] in self?.island.setCallExpandedHeight($0) }))
        host.frame = CGRect(x: island.bounds.midX - size.width / 2, y: 0, width: size.width, height: size.height)
        host.isHidden = true
        island.addSubview(host)
        callHost = host
    }

    func setOverviewHeight(_ height: CGFloat) { island.setOverviewHeight(height) }

    private func showOverview(_ open: Bool) {
        overviewModel.isOpen = open
        if open {
            overviewHost?.isHidden = false
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, !overviewModel.isOpen else { return }
                overviewHost?.isHidden = true
            }
        }
    }

    /// Esc while the overview is key closes the overview, never the window.
    override func cancelOperation(_ sender: Any?) {
        island.collapse()
    }

    /// N2: a running transfer is a state of its own; events become timed transients (the newest wins).
    func update(events: [NotchEvent], state: AppState, timing: NotchCallTiming = NotchCallTiming(),
                announceRinging: Bool = false, demo: Bool = false) {
        let phase = NotchCall.phase(state.remoteCall)
        callModel.demo = demo
        callModel.call = state.remoteCall
        callModel.deviceName = state.remoteCall.flatMap { state.device($0.deviceID)?.item.name } ?? ""
        callModel.severalPhones = state.connectedDevices.filter { $0.item.platform == .android }.count > 1
        callModel.ringingSince = timing.ringingSince
        if callModel.activeSince != timing.activeSince { callModel.activeSince = timing.activeSince }
        if announceRinging, let call = state.remoteCall {
            let who = call.caller.isEmpty ? call.applicationName : call.caller
            NSAccessibility.post(element: island, notification: .announcementRequested, userInfo: [
                .announcement: "Incoming call from \(who) on \(callModel.deviceName)",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
        island.setCall(phase)
        transferContent = state.activeTransfer.map {
            .transfer(name: $0.name, outgoing: $0.outgoing, percent: $0.percent)
        }
        island.setTransferring(transferContent != nil)
        compactModel.receivedFile = state.recentFiles.first?.url
        for event in events { show(NotchCompactContent(event)) }
        refreshCompact()
    }

    private func show(_ content: NotchCompactContent) {
        guard let transient = content.transient else { return }
        transientContent = content
        // One latch every 2 s at most, so a burst of notifications doesn't flicker.
        if NotchCompactModel.latches(content), lastLatch.map({ Date().timeIntervalSince($0) >= 2 }) ?? true {
            lastLatch = Date()
            compactModel.latch += 1
        }
        NSAccessibility.post(element: island, notification: .announcementRequested, userInfo: [
            .announcement: content.announcement,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        island.setTransient(transient)
        transientWork?.cancel()
        pasteboardWatch?.invalidate()
        pasteboardWatch = nil
        let work = DispatchWorkItem { [weak self] in self?.endTransient() }
        transientWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + transient.duration, execute: work)
        if transient == .clipboard {
            // The phone's text is already on the pasteboard; a later change means it is no longer there.
            let count = NSPasteboard.general.changeCount
            let watch = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                if NSPasteboard.general.changeCount != count { self?.endTransient() }
            }
            RunLoop.main.add(watch, forMode: .common)
            pasteboardWatch = watch
        }
    }

    private func endTransient() {
        transientWork?.cancel()
        transientWork = nil
        pasteboardWatch?.invalidate()
        pasteboardWatch = nil
        transientContent = nil
        island.setTransient(nil)
        refreshCompact()
    }

    /// The wings show the content of the state the island resolved to (none while expanded or idle).
    private func refreshCompact() {
        let state = island.currentState
        let content: NotchCompactContent?
        switch state {
        case .arrive, .clipboard, .message, .sent, .ended: content = transientContent
        case .transfer: content = transferContent
        case .dropReady, .drop: content = dropContent
        case .media: content = mediaContent
        case .unread: content = .unread
        case .attention: content = attentionLine.map { .attention(text: $0) }
        default: content = nil
        }
        compactModel.width = state.spec.width * notch.width
        if compactModel.content != content { compactModel.content = content }
        callModel.state = state
        callHost?.isHidden = ![.ringing, .call, .callExpanded].contains(state)
        if overviewModel.isOpen != (state == .overview) {
            showOverview(state == .overview)
            if state == .overview { onOverviewOpened?() }
        }
    }

    /// A file drag started or ended: the shape becomes a drop target and takes the drag (the panel
    /// stops being click-through for the drag's duration).
    func fileDrag(_ dragging: Bool, targetName: String?) {
        dropContent = dragging ? .dropTarget(name: targetName) : nil
        ignoresMouseEvents = !dragging
        island.setDrag(dragging ? .ready : .none)
        refreshCompact()
    }

    /// The controller's teardown; an AppKit-initiated close is not one.
    func tearDown() {
        transientWork?.cancel()
        pasteboardWatch?.invalidate()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        island.stop()
        close()
    }

    /// Ordering a key non-activating panel out hands the keyboard back to the active app's window.
    private func giveBackKeyboard() {
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    private func pointerMoved() {
        let location = NSEvent.mouseLocation
        let inside: Bool
        if frame.contains(location) {
            inside = island.shapeContains(island.convert(convertPoint(fromScreen: location), from: nil))
        } else {
            inside = false
        }
        if ignoresMouseEvents == inside { ignoresMouseEvents = !inside }
        island.setHovering(inside)
    }
}

/// Draws the shape and runs the springs only while it moves.
final class NotchIslandView: NSView {
    var onExpand: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onStateChange: ((NotchState) -> Void)?
    var onFileDrop: (([URL]) -> Bool)?

    private let notch: NotchGeometry
    private let shape = CAShapeLayer()
    private var inputs = NotchInputs()
    private var width: NotchSpring
    private var height: NotchSpring
    private var radius: NotchSpring
    private var timer: Timer?
    private var lastTick: TimeInterval = 0
    private var hoverWork: DispatchWorkItem?
    private var breathPhase: TimeInterval = 0
    /// The overview's measured content height; the spec height is only its upper bound.
    private var overviewHeight: CGFloat?
    private var callExpandedHeight: CGFloat?

    /// Hover is a hint only, after a short dwell: the pointer crosses the notch on every trip to a menu.
    static let hoverDwell: TimeInterval = 0.2

    init(frame: CGRect, notch: NotchGeometry) {
        self.notch = notch
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let rest = notch.rest(hover: false)
        width = .width(rest.width, reduceMotion: reduce)
        height = .height(rest.height, reduceMotion: reduce)
        radius = .radius(rest.radius, reduceMotion: reduce)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .clear
        shape.fillColor = NSColor.black.cgColor
        layer?.addSublayer(shape)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateAccessibility()
        redraw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    /// Keys for the overview first (the file preview: Space, ←/→, Esc), then Esc closes the overview.
    var onKey: ((UInt16, NSEvent.ModifierFlags) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event.keyCode, event.modifierFlags.intersection(.deviceIndependentFlagsMask)) == true { return }
        if event.keyCode == 53 { collapse() } else { super.keyDown(with: event) }
    }
    /// The panel is never key before the click, and that first click must open the overview.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var state: NotchState { inputs.resolve }
    var currentState: NotchState { state }

    func setTransient(_ transient: NotchTransient?) { update { $0.transient = transient } }
    func setDrag(_ drag: NotchInputs.Drag) { update { $0.drag = drag } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard inputs.drag != .none, !FileDropTargets.fileURLs(from: sender.draggingPasteboard).isEmpty else { return [] }
        update { $0.drag = .over }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if inputs.drag == .over { update { $0.drag = .ready } }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = FileDropTargets.fileURLs(from: sender.draggingPasteboard)
        update { $0.drag = .none }
        return !urls.isEmpty && (onFileDrop?(urls) ?? false)
    }
    func setTransferring(_ transferring: Bool) { update { $0.transferring = transferring } }
    func setMediaPlaying(_ playing: Bool) { update { $0.mediaPlaying = playing } }
    func setUnread(_ unread: Bool) { if inputs.unread != unread { update { $0.unread = unread } } }
    func setAttention(_ attention: Bool) { if inputs.attention != attention { update { $0.attention = attention } } }

    func shapeContains(_ point: CGPoint) -> Bool {
        shape.path?.contains(point) ?? false
    }

    func setHovering(_ hovering: Bool) {
        guard hovering else {
            hoverWork?.cancel()
            hoverWork = nil
            if inputs.hovering { update { $0.hovering = false } }
            return
        }
        guard !inputs.hovering, hoverWork == nil, NSEvent.pressedMouseButtons == 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.hoverWork = nil
            self?.update { $0.hovering = true }
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDwell, execute: work)
    }

    /// The overview, or the expanded call while a call is active; never during ringing.
    var isOpen: Bool { inputs.overviewOpen || inputs.callExpanded }

    func expand() {
        guard !isOpen else { return }
        switch inputs.call {
        case .ringing: return
        // UX 2026-11-26: the overview, with the call as its first section (Hang Up and the rest).
        case .active, .none: update { $0.overviewOpen = true }
        }
        onExpand?()
    }

    func collapse() {
        guard isOpen else { return }
        update { $0.overviewOpen = false; $0.callExpanded = false }
        onCollapse?()
    }

    /// Ringing replaces an open overview; a call that is no longer active closes its expanded view.
    func setCall(_ call: NotchInputs.Call) {
        guard call != inputs.call else { return }
        let wasOpen = isOpen
        update {
            $0.call = call
            if call != .active { $0.callExpanded = false }
            if call == .ringing { $0.overviewOpen = false }
        }
        if wasOpen && !isOpen { onCollapse?() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        hoverWork?.cancel()
        hoverWork = nil
    }

    override func mouseDown(with event: NSEvent) {
        if isOpen {
            // The top band (notch height) closes the overview.
            if convert(event.locationInWindow, from: nil).y <= notch.height { collapse() }
            return
        }
        expand()
    }

    override func cancelOperation(_ sender: Any?) {
        collapse()
    }

    override func accessibilityPerformPress() -> Bool {
        isOpen ? collapse() : expand()
        return true
    }

    private func update(_ change: (inout NotchInputs) -> Void) {
        let before = state
        change(&inputs)
        guard state != before else { return }
        updateAccessibility()
        onStateChange?(state)
        animate()
    }

    private func updateAccessibility() {
        setAccessibilityLabel(state == .overview ? "\(ProductName.display) overview" : "\(ProductName.display): open overview")
    }

    func setOverviewHeight(_ height: CGFloat) {
        guard height > 0, height != overviewHeight else { return }
        overviewHeight = height
        if state == .overview { animate() }
    }

    func setCallExpandedHeight(_ height: CGFloat) {
        guard height > 0, height != callExpandedHeight else { return }
        callExpandedHeight = height
        if state == .callExpanded { animate() }
    }

    private func goal() -> (CGFloat, CGFloat, CGFloat) {
        if state == .idle || state == .hover {
            let rest = notch.rest(hover: state == .hover)
            return (rest.width, rest.height, rest.radius)
        }
        let spec = state.spec
        var height = spec.height * notch.height
        if state == .overview, let overviewHeight { height = min(height, max(overviewHeight, notch.height * 2)) }
        if state == .callExpanded, let callExpandedHeight { height = min(height, max(callExpandedHeight, notch.height * 2)) }
        return (spec.width * notch.width, height, spec.radius * notch.height)
    }

    /// Springs run on a timer only until they settle; at rest nothing is scheduled.
    private func animate() {
        guard timer == nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastTick
        lastTick = now
        let (w, h, r) = goal()
        // Ringing breathes ±4 pt in width at 1.1 Hz: the only lasting animation (none with Reduce Motion).
        let breathing = state == .ringing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if breathing { breathPhase += dt }
        // Outward only (0…8 pt), so the Decline / Accept targets never move or get clipped.
        width.step(toward: breathing ? w + 4 + 4 * sin(breathPhase * 2 * .pi * 1.1) : w, dt: dt)
        height.step(toward: h, dt: dt)
        radius.step(toward: r, dt: dt)
        redraw()
        if !breathing, width.isSettled(at: w), height.isSettled(at: h), radius.isSettled(at: r) {
            width.value = w; height.value = h; radius.value = r
            redraw()
            timer?.invalidate()
            timer = nil
        }
    }

    private func redraw() {
        let f = NotchOutline.fillet(width: width.value, height: height.value, notchWidth: notch.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = NotchOutline.path(width: width.value, height: height.value, radius: radius.value,
                                       fillet: f, centerX: bounds.midX)
        CATransaction.commit()
    }
}
