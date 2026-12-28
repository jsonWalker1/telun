import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Notch island N1: the overview opened by a click. Top band at notch level
/// (device left of the camera, state right of it), the device selector, the selected device's
/// commands as tiles, and a footer. Reads only AppState; acts only through AppActions.
@MainActor
final class NotchOverviewModel: ObservableObject {
    @Published var isOpen = false
    /// The inline Quick Look preview of a received file (opened on purpose: Space or "Quick Look").
    @Published var previewURL: URL?
    /// The batch preview (ux 2026-11-22): a stack's files, or every received file ("N more"), with a
    /// filmstrip, a selection and bulk actions. Only one of [previewURL] and [batch] is open.
    @Published var batch: BatchScope?
    @Published var current: URL?
    @Published var selected: Set<URL> = []
    /// The batch shows one file large instead of the grid (a double-click; Space opens Quick Look).
    @Published var large = false
    private var lastToggled: URL?
    /// The received files in tile order, and the one under the pointer (Space previews it).
    var files: [URL] = []
    var groups: [RecentGroup] = []
    var hoveredURL: URL?
    /// A stack's id, or [BatchScope.moreID] for the "N more" tile, under the pointer.
    var hoveredGroup: String?
    /// Set by the view: takes files off the Recently Received list (the files stay on disk).
    var onRemove: ([URL]) -> Void = { _ in }
    /// TLN-0025: Space shows the file in macOS Quick Look (large, zoomable, ←/→ through these files),
    /// as in Finder; the in-notch preview was too small to see a photo. Set by the panel.
    var onQuickLook: ([URL], Int) -> Void = { _, _ in }

    func quickLook(_ urls: [URL], at url: URL?) {
        guard !urls.isEmpty else { return }
        onQuickLook(urls, url.flatMap { urls.firstIndex(of: $0) } ?? 0)
    }

    struct BatchScope: Equatable {
        static let moreID = "more"
        /// nil: every received file.
        let groupID: String?
    }

    /// The batch's files in filmstrip order.
    var batchFiles: [URL] {
        guard let batch else { return [] }
        guard let id = batch.groupID else { return groups.flatMap(\.urls) }
        return groups.first { $0.id == id }?.urls ?? []
    }

    /// What an action acts on: the selection, or with none the whole batch.
    var scope: [URL] {
        let all = batchFiles
        return selected.isEmpty ? all : all.filter(selected.contains)
    }

    /// A drag from a selected file carries the selection (Finder's rule); otherwise that file.
    func dragURLs(for url: URL) -> [URL] {
        selected.contains(url) ? batchFiles.filter(selected.contains) : [url]
    }

    func openBatch(_ groupID: String?, selectAll: Bool = false) {
        previewURL = nil
        batch = BatchScope(groupID: groupID)
        let all = batchFiles
        current = all.first
        selected = selectAll ? Set(all) : []
        large = false
        lastToggled = nil
        guard let first = all.first else { return }
        let header = groupID.flatMap { id in groups.first { $0.id == id } }.map { "\($0.label) from \($0.newest.from)" }
            ?? "\(all.count) received files"
        Self.announce("Preview, \(header)")
        _ = first
    }

    func closeBatch() {
        batch = nil
        large = false
        current = nil
        selected = []
        lastToggled = nil
    }

    /// Click toggles; Shift-click selects the range from the last toggled file.
    func toggle(_ url: URL, range: Bool = false) {
        let all = batchFiles
        if range, let anchor = lastToggled, let a = all.firstIndex(of: anchor), let b = all.firstIndex(of: url) {
            selected.formUnion(all[min(a, b)...max(a, b)])
        } else if selected.contains(url) {
            selected.remove(url)
        } else {
            selected.insert(url)
        }
        lastToggled = url
        Self.announce("\(selected.count) selected")
    }

    func selectAll(_ on: Bool) {
        selected = on ? Set(batchFiles) : []
        Self.announce(on ? "\(selected.count) selected" : "Selection cleared")
    }

    func remove(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        onRemove(urls)
        Self.announce("Removed \(urls.count) from list")
    }

    /// After the list changed: a gone batch closes, gone files leave the selection.
    func reconcile(_ list: [RecentFile]) {
        files = list.map(\.url)
        groups = RecentFiles.groups(list)
        if let url = previewURL, !files.contains(url) { previewURL = nil }
        guard batch != nil else { return }
        let all = batchFiles
        if all.isEmpty { closeBatch(); return }
        selected.formIntersection(all)
        if let current, !all.contains(current) { self.current = all.first }
    }

    /// Space toggles a preview (a stack's or "N more": the batch preview), ←/→ browse, Esc closes;
    /// in a preview Return shows in Finder, ⌘O opens, ⌘C copies, ⌫ removes from the list, ⌘A
    /// selects. false: not handled here.
    func handleKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let command = modifiers.contains(.command), shift = modifiers.contains(.shift)
        if batch != nil { return handleBatchKey(keyCode, command: command, shift: shift) }
        switch keyCode {
        case 49:
            if previewURL != nil { quickLook(files, at: previewURL); return true }
            if let group = hoveredGroup { openBatch(group == BatchScope.moreID ? nil : group); return true }
            if let url = hoveredURL { quickLook(files, at: url); return true }
            // No batches known (grouping off, or files set directly): the first file.
            guard let first = groups.first else {
                guard let file = files.first else { return false }
                quickLook(files, at: file)
                return true
            }
            if first.files.count > 1 { openBatch(first.id) } else { quickLook(files, at: first.newest.url) }
            return true
        case 0 where command:
            if let group = hoveredGroup { openBatch(group == BatchScope.moreID ? nil : group, selectAll: true); return true }
            guard let url = previewURL ?? hoveredURL, let group = groups.first(where: { $0.urls.contains(url) }) else { return false }
            openBatch(group.id, selectAll: true)
            return true
        case 123, 124:
            guard let current = previewURL, let index = files.firstIndex(of: current) else { return false }
            let next = index + (keyCode == 123 ? -1 : 1)
            if files.indices.contains(next) { previewURL = files[next] }
            return true
        case 36, 76:
            guard let url = previewURL else { return false }
            ReceivedFileActions.showInFinder([url])
            return true
        case 31 where command:
            guard let url = previewURL, RecentFiles.canOpen([url]) else { return previewURL != nil }
            ReceivedFileActions.open([url])
            return true
        case 8 where command:
            guard let url = previewURL else { return false }
            ReceivedFileActions.copy([url])
            return true
        case 51:
            guard let url = previewURL else { return false }
            previewURL = nil
            remove([url])
            return true
        case 53:
            guard previewURL != nil else { return false }
            previewURL = nil
            return true
        default:
            return false
        }
    }

    private func handleBatchKey(_ keyCode: UInt16, command: Bool, shift: Bool) -> Bool {
        let all = batchFiles
        switch keyCode {
        case 49:
            // TLN-0025: Quick Look over the batch (a double-click still shows one file large here).
            if current == nil { current = all.first }
            quickLook(all, at: current)
        case 53:
            if large { large = false } else if selected.isEmpty { closeBatch() } else { selectAll(false) }
        case 123, 124:
            guard let current, let index = all.firstIndex(of: current) else { self.current = all.first; return true }
            let next = index + (keyCode == 123 ? -1 : 1)
            guard all.indices.contains(next) else { return true }
            if shift { selected.insert(current); selected.insert(all[next]); lastToggled = all[next] }
            self.current = all[next]
        case 0 where command:
            selectAll(!shift)
        case 36, 76:
            ReceivedFileActions.showInFinder(scope)
        case 31 where command:
            if RecentFiles.canOpen(scope) { ReceivedFileActions.open(scope) }
        case 8 where command:
            ReceivedFileActions.copy(scope)
        case 51:
            remove(scope)
        default:
            return false
        }
        return true
    }

    static func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// What the notch does with received files: the same for one file and for a batch.
@MainActor
enum ReceivedFileActions {
    static func showInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Only when [RecentFiles.canOpen] allows it; each default app gets its files in one call (so
    /// Preview opens one window for a batch of photos).
    static func open(_ urls: [URL]) {
        guard RecentFiles.canOpen(urls) else { return }
        let byApp = Dictionary(grouping: urls) { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        for (app, files) in byApp {
            if let app {
                NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                showInFinder(files)
            }
        }
    }

    /// The files themselves on the pasteboard, to paste into Finder or Mail (Telun never sends the
    /// Mac's clipboard on its own).
    static func copy(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
    }
}

struct NotchOverviewView: View {
    @ObservedObject var model: NotchOverviewModel
    @ObservedObject var appState: AppStateStore
    @ObservedObject var selection: DeviceSelection
    @ObservedObject var settings: TelunSettings
    @ObservedObject var mediaRemote: MediaRemoteController
    let notch: NotchGeometry
    let size: CGSize
    let actions: AppActions
    let onClose: () -> Void
    let onOpenSettings: (SettingsTab?) -> Void
    /// The content's height, so the shape fits it (taller with a player, shorter without).
    let onHeight: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clearPending = false
    @State private var clearWork: DispatchWorkItem?
    @State private var hoverFiles = false
    /// "Send the file you're working on" (ux 2026-11-22): found when the notch opens.
    @State private var suggestions: [SuggestedFile] = []
    @State private var hoverNotes = false

    /// Side padding of the content column below the camera band.
    private static let contentInset: CGFloat = 22

    private var state: AppState { appState.state }
    private var connected: [DeviceState] { state.connectedDevices }
    private var selected: DeviceState? {
        let context = SelectedDeviceContext.make(items: connected.map(\.item),
                                                 selectedDeviceID: selection.selectedDeviceID,
                                                 routedDeviceID: state.routedDeviceID)
        return (context.selected ?? context.routed).flatMap { state.device($0.deviceID) } ?? connected.first
    }
    private var wing: CGFloat { max(0, (size.width - notch.width) / 2) }

    var body: some View {
        VStack(spacing: 0) {
            band
            // A notch surface, not a settings panel: no headers, no footer, sections apart by space;
            // the rest (Settings…, history, clearing) is in the context menu and on hover.
            VStack(alignment: .leading, spacing: 18) {
                // N4: an unresolved trust operation, one compact line (Details expands it), above everything else.
                NotchTrustWarnings(warnings: state.trustWarnings) { actions.dismissTrustWarning($0) }
                // UX 2026-11-26: during a call the overview opens with the call first.
                if let call = state.remoteCall, NotchCall.phase(call) == .active { callSection(call) }
                // ux 2026-12-13: who needs the user and why, also while another device is connected.
                if !state.attentionDevices.isEmpty { attentionRows }
                if connected.count > 1 { selector }
                if let selected {
                    if settings.suggestWorkingFile, !suggestions.isEmpty { suggestionChips(to: selected) }
                    // N5: the player of the phone the music comes from (as in the panel, MD-10).
                    if settings.notchShowsMusic, mediaRemote.deviceID == selected.id, mediaRemote.state.hasSession {
                        MediaRemoteCard(media: mediaRemote)
                    }
                    tiles(for: selected)
                } else {
                    emptyState
                }
                if let arrival = state.clipboardArrival, arrival.sensitive != nil { NotchSensitiveClipboardRow(arrival: arrival, actions: actions) }
                if !state.recentFiles.isEmpty { recentFiles }
                // PROD-10: with the notch on, the phone's shade is here; history shows only without it.
                if showsStack {
                    // TLN-0017: every phone's notifications, each under its name (the selector orders them).
                    let state = self.state
                    NotchStackSection(
                        stack: state.notificationStack,
                        selectedDeviceID: selected?.id,
                        deviceName: { id in state.device(id)?.item.name ?? state.pairedDevices.first { $0.id == id }?.name ?? "Phone" },
                        isConnected: { id in state.device(id)?.item.isConnected == true },
                        actions: actions
                    )
                }
                else if showsNotifications { notifications }
            }
            // Exactly the shape's width less the padding: a row that is wider than that (or that shrinks
            // when a feature is off and its tiles go) must not shift the whole column off the centre.
            .frame(width: max(0, size.width - 2 * Self.contentInset), alignment: .leading)
            .contentShape(Rectangle())
            .contextMenu { backgroundMenu }
            .padding(.horizontal, Self.contentInset)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .frame(width: size.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: NotchOverviewHeightKey.self, value: proxy.size.height)
        })
        .onPreferenceChange(NotchOverviewHeightKey.self) { onHeight($0) }
        .frame(width: size.width, height: size.height, alignment: .top)
        .foregroundStyle(Ink.ink)
        .environment(\.colorScheme, .dark)
        // Content never stretches: it fades in after the shape starts to grow and out before it shrinks.
        .opacity(model.isOpen ? 1 : 0)
        .scaleEffect(model.isOpen || reduceMotion ? 1 : 0.94, anchor: .top)
        .blur(radius: model.isOpen || reduceMotion ? 0 : 6)
        .animation(model.isOpen ? .easeOut(duration: 0.2).delay(0.08) : .easeIn(duration: 0.13), value: model.isOpen)
        .onChange(of: model.isOpen) { _, open in
            // Telemetry (battery) is sampled only while something shows it.
            actions.panelShows(open ? selected?.id : nil)
            if !open {
                commitClear()
                model.previewURL = nil
                model.closeBatch()
            } else if settings.suggestWorkingFile {
                let folders = [settings.receiveFolderPath, settings.syncFolderPath].map { URL(fileURLWithPath: $0, isDirectory: true) }
                Task { suggestions = await FileSuggester.suggestions(excluding: folders) }
            }
        }
        .onChange(of: selection.selectedDeviceID) {
            if model.isOpen { actions.panelShows(selected?.id) }
        }
    }

    // MARK: Top band: left and right of the camera, notch height

    private var band: some View {
        let (dot, words) = headerStatus
        return Button(action: onClose) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: selected.map { glyph(for: $0.item) } ?? "link")
                        .font(.system(size: 12, weight: .medium))
                    Text(selected?.item.name ?? ProductName.display)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .frame(width: wing - 24, alignment: .leading)
                .padding(.leading, 24)
                Color.clear.frame(width: notch.width)
                HStack(spacing: 6) {
                    InkStatusDot(status: dot)
                    Text(selected.map(DeviceBand.statusLine) ?? words)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                }
                .frame(width: wing - 24, alignment: .trailing)
                .padding(.trailing, 24)
            }
            .frame(height: notch.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected.map(DeviceBand.accessibilityLabel) ?? "\(ProductName.display), \(words)")
        .accessibilityHint("Closes the overview")
    }

    private var headerStatus: (InkStatus, String) {
        DeviceBand.status(connected: connected.count,
                          attention: !state.attentionDevices.isEmpty || state.identityRecovery != nil || !state.trustWarnings.isEmpty,
                          connecting: { if case .connecting = state.pairingFlow { return true }; return false }())
    }

    private func glyph(for item: DeviceListItem) -> String {
        item.platform == .android ? "smartphone" : "laptopcomputer"
    }

    // MARK: Device selector (2+ connected): the panel's selection, never a "main" device

    private var selector: some View {
        HStack(spacing: 6) {
            ForEach(connected) { device in
                let isSelected = device.id == selected?.id
                Button { selection.selectedDeviceID = device.id } label: {
                    Text(device.item.name)
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isSelected ? Ink.chip : Color.clear,
                                    in: RoundedRectangle(cornerRadius: Ink.Radius.button, style: .continuous))
                        .overlay(alignment: .bottom) {
                            if isSelected { Rectangle().fill(Ink.filament).frame(height: 2).padding(.horizontal, 8) }
                        }
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? Ink.ink : Ink.muted)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: Tiles: the same commands, order, symbols and labels as the panel

    private func tiles(for device: DeviceState) -> some View {
        HStack(spacing: 8) {
            ForEach(device.commands, id: \.self) { command in
                let look = command.look(deviceName: device.item.name)
                Button {
                    onClose()
                    actions.perform(command, on: device.id)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: look.icon).font(.system(size: 16))
                        Text(look.title.replacingOccurrences(of: "…", with: "")).font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(Ink.chip, in: RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(look.help.isEmpty ? look.title : look.help)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if state.attentionDevices.isEmpty {
            Text("No device connected")
                .font(.callout)
                .foregroundStyle(Ink.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// TLS-30 (ux 2026-12-13): one row per device that needs the user (at most two; the rest is counted). Re-pair only for a fact (the device said it
    /// forgot this Mac), never for a guess: the panel's card has the details.
    private var attentionRows: some View {
        let devices = state.attentionDevices
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(devices.prefix(2)) { device in
                let item = device.item
                HStack(spacing: 10) {
                    Image(systemName: glyph(for: item)).font(.system(size: 14)).foregroundStyle(Ink.muted).frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1)
                        Text(item.statusText).font(.caption)
                            .foregroundStyle(item.isHint ? Ink.muted : Color(nsColor: .systemOrange))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.name), \(item.statusText.lowercased())")
                    Spacer(minLength: 8)
                    if item.forgotThisMac, device.canRepair {
                        Button("Re-pair…") { onClose(); actions.showQrPairing(repair: item.deviceID) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .accessibilityLabel("Re-pair \(item.name)")
                    }
                }
            }
            if devices.count > 2 {
                Text("\(devices.count - 2) more need attention · open the menu bar panel").font(.caption).foregroundStyle(Ink.muted)
            }
        }
    }

    // MARK: The file you're working on, one click to the phone (ux 2026-11-22)

    /// ux 2026-11-22: one light row of up to three chips, no title; hover shows the details.
    private func suggestionChips(to device: DeviceState) -> some View {
        HStack(spacing: 6) {
            ForEach(suggestions, id: \.url) { file in
                SuggestionChip(file: file, device: device, activeTransfer: state.activeTransfer,
                               finishedSends: state.finishedSends, actions: actions)
            }
        }
        .frame(height: 28, alignment: .leading)
    }

    static func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    // MARK: Recently Received: plain icons like the desktop (Quick Look thumbnails); drag out, click: Finder

    private var recentFiles: some View {
        let groups = RecentFiles.groups(state.recentFiles)
        // TLN-0026 (owner 2026-11-29): with many received files every stack and file is a tile in a grid
        // that scrolls (two rows high); one row looks as before. No "N more" tile hides any of them.
        let perRow = RecentFiles.visibleGroups + 1
        let rows = (groups.count + perRow - 1) / perRow
        return VStack(alignment: .leading, spacing: 6) {
            ScrollView(.vertical, showsIndicators: rows > 2) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(88), spacing: 8, alignment: .top), count: perRow),
                          alignment: .leading, spacing: 8) {
                    ForEach(groups) { group in
                        if group.files.count == 1 {
                            NotchFileTile(file: group.newest, model: model) { actions.removeRecentFiles([group.newest.url]) }
                        } else {
                            NotchStackTile(group: group, model: model) { model.remove(group.urls) }
                        }
                    }
                }
            }
            .frame(height: CGFloat(min(max(rows, 1), 2)) * 96 + (rows > 1 ? 8 : 0))
            .scrollDisabled(rows <= 2)
            if let batch = model.batch {
                NotchBatchPreview(model: model, header: batchHeader(batch, groups: groups))
                    .transition(reduceMotion ? .identity : .opacity)
            } else if let url = model.previewURL, let file = state.recentFiles.first(where: { $0.url == url }) {
                NotchFilePreview(file: file, position: (state.recentFiles.firstIndex(of: file) ?? 0) + 1,
                                 count: state.recentFiles.count) { model.previewURL = nil }
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.previewURL)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.batch)
        .overlay(alignment: .topTrailing) {
            sectionAction("xmark.circle", label: "Clear Recently Received",
                          help: "Clear Recently Received. The files stay on this Mac.", visible: hoverFiles) {
                actions.removeRecentFiles(nil)
            }
            .offset(y: -20)
        }
        .onHover { hoverFiles = $0 }
        .contextMenu {
            Button("Show All in Finder") { ReceivedFileActions.showInFinder(state.recentFiles.map(\.url)) }
            Button("Clear Recently Received") { actions.removeRecentFiles(nil) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recently Received")
        .accessibilityAction(named: "Clear Recently Received") { actions.removeRecentFiles(nil) }
        .onAppear {
            model.onRemove = { [actions] urls in actions.removeRecentFiles(urls) }
            model.reconcile(state.recentFiles)
        }
        .onChange(of: state.recentFiles) { _, files in model.reconcile(files) }
    }

    private func batchHeader(_ batch: NotchOverviewModel.BatchScope, groups: [RecentGroup]) -> String {
        guard let id = batch.groupID, let group = groups.first(where: { $0.id == id }) else {
            return "Recently Received · \(model.batchFiles.count) files"
        }
        return "\(group.label) from \(group.newest.from) · \(NotchTime.short(group.start))"
    }

    // MARK: Notifications: the last three (history is opt-in; hidden when off or empty)

    private var notificationItems: [NotificationHistoryItem] {
        Array(state.notificationHistory.sorted { $0.receivedAt > $1.receivedAt }.prefix(3))
    }

    private var showsStack: Bool {
        settings.notchIslandEnabled && !state.notificationStack.items.isEmpty
    }

    private var showsNotifications: Bool {
        settings.notificationHistoryEnabled && (clearPending || !notificationItems.isEmpty)
    }

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 0) {
            if clearPending {
                Button { undoClear() } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(InkChipButtonStyle())
                .font(.caption)
                .accessibilityLabel("Undo clear notification history")
            } else {
                ForEach(Array(notificationItems.enumerated()), id: \.element.id) { index, item in
                    Button { onClose(); onOpenSettings(.privacy) } label: {
                        HStack(spacing: 8) {
                            Text(item.title)
                                .font(.system(size: 12))
                                .foregroundStyle(Ink.ink)
                                .lineLimit(1)
                                .layoutPriority(0)
                            Spacer(minLength: 8)
                            // The first row's time gives way to the clear icon on hover.
                            Text("\(item.applicationName) · \(NotchTime.short(item.receivedAt))")
                                .font(.caption)
                                .foregroundStyle(Ink.muted)
                                .lineLimit(1)
                                .fixedSize()
                                .opacity(index == 0 && iconsVisible(hoverNotes) ? 0 : 1)
                        }
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.applicationName), \(item.title), \(item.receivedAt.formatted(.relative(presentation: .named)))")
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if !clearPending {
                sectionAction("trash", label: "Clear Notification History", help: "Clear Notification History", visible: hoverNotes) {
                    clearHistory()
                }
                .offset(y: 1)
            }
        }
        .onHover { hoverNotes = $0 }
        .contextMenu {
            Button("Show All Notifications…") { onClose(); onOpenSettings(.privacy) }
            Button("Clear Notification History") { clearHistory() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notifications")
        .accessibilityAction(named: "Show All Notifications") { onClose(); onOpenSettings(.privacy) }
        .accessibilityAction(named: "Clear Notification History") { clearHistory() }
    }

    // MARK: The call in progress (UX 2026-11-26): caller, then the phone's call actions

    private func callSection(_ call: RemoteCallStatus) -> some View {
        let caller = NotchCall.caller(call, contactName: actions.callerName(call))
        let parts = NotchCall.split(call.actions)
        let buttons = (parts.answer.map { [$0] } ?? []) + parts.others + (parts.decline.map { [$0] } ?? [])
        let phones = connected.filter { $0.item.platform == .android }
        let phone = phones.count > 1 ? state.device(call.deviceID).map { " · \($0.item.name)" } ?? "" : ""
        return VStack(alignment: .leading, spacing: 8) {
            Text("On Call\(phone)").font(.caption).foregroundStyle(Ink.muted)
            HStack(spacing: 8) {
                Text(caller.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .truncationMode(caller.titleIsNumber ? .head : .tail)
                if let number = caller.number {
                    Text(number).font(.caption).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.head)
                }
            }
            HStack(spacing: 8) {
                if buttons.isEmpty {
                    Text("Use the phone to control this call.").font(.caption).foregroundStyle(Ink.muted)
                }
                ForEach(buttons) { action in
                    Button(action.title) { actions.callAction(action) }
                        .buttonStyle(NotchCallButtonStyle(role: NotchCall.isEnd(action.title) ? .end : NotchCall.isAnswer(action.title) ? .answer : .other))
                        .disabled(call.actionSent)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("On call with \(caller.number.map { "\(caller.title), \($0)" } ?? caller.title)")
    }

    /// Section actions are icons that show on hover (always with VoiceOver on), never words.
    private func iconsVisible(_ hovering: Bool) -> Bool { hovering || NSWorkspace.shared.isVoiceOverEnabled }

    private func sectionAction(_ symbol: String, label: String, help: String, visible: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Ink.muted)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
        .opacity(iconsVisible(visible) ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
    }

    /// Right-click anywhere on the overview: what used to be words on the surface.
    @ViewBuilder private var backgroundMenu: some View {
        Button("Settings…") { onClose(); onOpenSettings(nil) }
        if settings.notificationHistoryEnabled {
            Button("Notification History…") { onClose(); onOpenSettings(.privacy) }
            if !state.notificationHistory.isEmpty { Button("Clear Notification History") { clearHistory() } }
        } else {
            Button("Turn On Notification History…") { onClose(); onOpenSettings(.privacy) }
        }
        if !state.recentFiles.isEmpty { Button("Clear Recently Received") { actions.removeRecentFiles(nil) } }
    }

    /// Clearing deletes stored history: the rows go at once, the store is cleared after 5 s or when
    /// the overview closes, whichever comes first; Undo in between keeps everything.
    private func clearHistory() {
        clearPending = true
        let work = DispatchWorkItem { commitClear() }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Notification history cleared", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func undoClear() {
        clearWork?.cancel()
        clearWork = nil
        clearPending = false
    }

    private func commitClear() {
        guard clearPending else { return }
        clearWork?.cancel()
        clearWork = nil
        clearPending = false
        actions.clearNotificationHistory()
    }

}

private struct NotchOverviewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One suggested file: icon + name; a click sends it to the device. The icon slot shows the state
/// (a spinner, then a check for 3 s, or a warning to click again); the name stays.
private struct SuggestionChip: View {
    let file: SuggestedFile
    let device: DeviceState
    let activeTransfer: TransferSummary?
    let finishedSends: [String: FinishedSend]
    let actions: AppActions

    enum Phase { case idle, preparing, sending, sent, failed }
    @State private var phase = Phase.idle
    @State private var percent = 0
    /// Sends already finished when this one started (the new one is the result).
    @State private var known: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var name: String { device.item.name }

    var body: some View {
        Button(action: send) {
            HStack(spacing: 6) {
                stateIcon.frame(width: 16, height: 16)
                Text(file.sentName)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 120, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Ink.chip, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(phase == .preparing || phase == .sending)
        .help(help)
        .accessibilityLabel("Send \(file.sentName) to \(name)")
        .accessibilityHint(FileSuggester.subtitle(file))
        .onChange(of: activeTransfer) { _, transfer in
            guard phase == .sending, let transfer, transfer.outgoing, transfer.name == file.sentName else { return }
            percent = transfer.percent ?? percent
        }
        .onChange(of: finishedSends) { _, sends in
            // The phone saved it (or the send ended otherwise): a small file never shows progress.
            guard phase == .sending,
                  let result = sends.first(where: { !known.contains($0.key) && $0.value.name == file.sentName })?.value else { return }
            phase = result.saved ? .sent : .failed
            NotchOverviewView.announce(result.saved ? "Sent \(file.sentName) to \(name)" : "Couldn't send \(file.sentName)")
            if result.saved {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if phase == .sent { phase = .idle } }
            }
        }
    }

    @ViewBuilder private var stateIcon: some View {
        switch phase {
        case .preparing, .sending:
            ProgressView().controlSize(.mini)
        case .sent:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.filament)
        case .failed:
            // The warning triangle is orange.
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
        case .idle:
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable()
        }
    }

    private var help: String {
        switch phase {
        case .idle: "\u{201C}\(file.sentName)\u{201D} · \(FileSuggester.subtitle(file))"
        case .preparing: "Making a \(file.export?.kind ?? "") copy…"
        case .sending: percent > 0 ? "Sending to \(name)… \(percent)%" : "Sending to \(name)…"
        case .sent: "Sent to \(name)"
        case .failed: "Couldn't send to \(name) · Click to try again"
        }
    }

    private func send() {
        percent = 0
        known = Set(finishedSends.keys)
        NotchOverviewView.announce("Sending \(file.sentName)")
        guard file.export != nil else {
            phase = .sending
            actions.sendFiles([file.url], to: device.id)
            return
        }
        phase = .preparing
        Task {
            guard let copy = await FileSuggester.exportCopy(file) else {
                phase = .failed
                NotchOverviewView.announce("Couldn't make a copy for the phone")
                return
            }
            phase = .sending
            actions.sendFiles([copy], to: device.id)
        }
    }
}

/// One received file, like an icon on the desktop: a Quick Look thumbnail (the Finder icon until it
/// loads), the name under it, no background at rest; a native drag source; click shows it in Finder.
private struct NotchFileTile: View {
    let file: RecentFile
    @ObservedObject var model: NotchOverviewModel
    let onRemove: () -> Void
    @State private var hoverSwitch: DispatchWorkItem?
    @State private var thumbnail: NSImage?
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: file.url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
            Text(file.name)
                .font(.caption2)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(6)
        .frame(width: 88, height: 96, alignment: .top)
        .background {
            if hovering || model.previewURL == file.url {
                RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous)
                    .fill(Ink.chip)
                    .overlay {
                        if contrast == .increased {
                            RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous).strokeBorder(Ink.muted, lineWidth: 1)
                        }
                    }
            }
        }
        // A click shows the file in the notch, as Space does (user 2026-11-22); Finder is in the menu.
        .overlay(FileDragSource(urls: { [file.url] }, onClick: {
            model.closeBatch()
            model.previewURL = model.previewURL == file.url ? nil : file.url
        }, onDoubleClick: {
            // ux 2026-11-29: a double-click opens, as in Finder; a file that cannot open gets Quick Look.
            if RecentFiles.canOpen([file.url]) { ReceivedFileActions.open([file.url]) } else { model.quickLook(model.files, at: file.url) }
        }))
        .onHover { inside in
            hovering = inside
            if inside { model.hoveredURL = file.url; model.hoveredGroup = nil } else if model.hoveredURL == file.url { model.hoveredURL = nil }
            // While a preview is open, resting on another tile shows that file (150 ms intent).
            hoverSwitch?.cancel()
            guard inside, model.previewURL != nil, model.previewURL != file.url else { return }
            let work = DispatchWorkItem { if model.hoveredURL == file.url, model.previewURL != nil { model.previewURL = file.url } }
            hoverSwitch = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        .contextMenu {
            Button("Quick Look") { model.quickLook(model.files, at: file.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Button("Open") { NSWorkspace.shared.open(file.url) }
            Divider()
            Button("Remove from List", action: onRemove)
        }
        .help("\(file.name) — from \(file.from). Click to see it; drag it anywhere.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.name), received from \(file.from), \(file.at.formatted(.relative(presentation: .named)))")
        .accessibilityHint("Activate to see it; drag to move a copy")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.previewURL = file.url }
        .accessibilityAction(named: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
        // ux 2026-11-29 (TLN-0025): the file VoiceOver is on, not the one under the pointer.
        .accessibilityAction(named: "Quick Look") { model.quickLook(model.files, at: file.url) }
        .accessibilityAction(named: "Open") { if RecentFiles.canOpen([file.url]) { ReceivedFileActions.open([file.url]) } }
        .task(id: file.url) { thumbnail = await NotchThumbnails.image(for: file.url) }
    }
}

/// Quick Look thumbnails for the notch, cached by file URL.
@MainActor
enum NotchThumbnails {
    private static var cache: [URL: NSImage] = [:]

    static func image(for url: URL) async -> NSImage? {
        if let cached = cache[url] { return cached }
        if cache.count > 200 { cache.removeAll() }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 56, height: 56), scale: scale,
                                                   representationTypes: .thumbnail)
        request.iconMode = true
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        cache[url] = representation.nsImage
        return representation.nsImage
    }

    /// The large preview: the content itself (no icon fallback; nil means "No Preview Available").
    static func preview(for url: URL) async -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 620, height: 260), scale: scale,
                                                   representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

/// A batch of received files as one stack (ux 2026-11-22): the newest file's thumbnail on two
/// layers, a count badge, the batch's noun. Click shows them all in Finder; drag carries them all;
/// Space previews and selects.
private struct NotchStackTile: View {
    let group: RecentGroup
    @ObservedObject var model: NotchOverviewModel
    let onRemove: () -> Void
    @State private var thumbnail: NSImage?
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.line)
                    .frame(width: 44, height: 44).offset(x: 6, y: -6)
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.chip)
                    .frame(width: 48, height: 48).offset(x: 3, y: -3)
                Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: group.newest.url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 52, height: 52)
            }
            .frame(width: 56, height: 56)
            .overlay(alignment: .bottomTrailing) {
                Text("\(group.files.count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Ink.chip, in: Capsule())
                    .overlay { if contrast == .increased { Capsule().strokeBorder(Ink.muted, lineWidth: 1) } }
                    .offset(x: 6, y: 4)
            }
            Text(group.label)
                .font(.caption2)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(6)
        .frame(width: 88, height: 96, alignment: .top)
        .background {
            if hovering || model.batch?.groupID == group.id {
                RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous).fill(Ink.chip)
            }
        }
        // A click shows the batch in the notch (user 2026-11-22), not in Finder.
        // Closed: the stack drags all of its files, like a folder. Open: what the grid would act on,
        // the selection or else the batch (ux 2026-11-22: dragging it then moved every photo).
        .overlay(FileDragSource(urls: { model.batch?.groupID == group.id ? model.scope : group.urls }, onDoubleClick: { model.openBatch(group.id) }))
        .onHover { inside in
            hovering = inside
            if inside { model.hoveredGroup = group.id; model.hoveredURL = nil } else if model.hoveredGroup == group.id { model.hoveredGroup = nil }
        }
        .contextMenu {
            Button("Quick Look") { model.openBatch(group.id) }
            Button("Show All in Finder") { ReceivedFileActions.showInFinder(group.urls) }
            Divider()
            Button("Remove from List", action: onRemove)
        }
        .help("\(group.label) from \(group.newest.from). Click to see them; drag them anywhere.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.label) from \(group.newest.from), stack of \(group.files.count) files, \(group.start.formatted(.relative(presentation: .named)))")
        .accessibilityHint("Opens the files in the notch")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openBatch(group.id) }
        .accessibilityAction(named: "Quick Look") { model.openBatch(group.id) }
        .accessibilityAction(named: "Show All in Finder") { ReceivedFileActions.showInFinder(group.urls) }
        .accessibilityAction(named: "Remove from List", onRemove)
        .task(id: group.newest.url) { thumbnail = await NotchThumbnails.image(for: group.newest.url) }
    }
}

/// The batch preview (the user's idea, ux 2026-11-22): the current file large, a filmstrip to pick
/// and select, and actions that act on the selection, or with none on the whole batch.
private struct NotchBatchPreview: View {
    @ObservedObject var model: NotchOverviewModel
    let header: String
    @State private var image: NSImage?
    @State private var loaded = false
    @StateObject private var shareAnchor = ViewAnchor()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let all = model.batchFiles
        let scope = model.scope
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(header)
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button(model.selected.isEmpty ? "Select All" : "Deselect All") { model.selectAll(model.selected.isEmpty) }
                    .buttonStyle(.plain)
                    .font(.caption)
                Button { model.closeBatch() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Ink.chip, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Preview")
            }
            // ux 2026-11-22: a grid that scrolls with the wheel (a horizontal strip cannot in the
            // notch); Space or a double-click shows one file large in the same place.
            if model.large {
                largeView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64, maximum: 72), spacing: 6)], spacing: 6) {
                            ForEach(Array(all.enumerated()), id: \.element) { index, url in
                                NotchBatchCell(url: url, index: index, count: all.count, model: model).id(url)
                            }
                        }
                        .padding(4)
                    }
                    .frame(height: 250)
                    .onAppear { if let url = model.current { proxy.scrollTo(url) } }
                    .onChange(of: model.current) { _, url in
                        guard let url else { return }
                        if reduceMotion { proxy.scrollTo(url) } else { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(url) } }
                    }
                }
            }
            HStack(spacing: 6) {
                Text(model.selected.isEmpty ? "All \(all.count)" : "\(model.selected.count) of \(all.count) selected")
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Button("Show in Finder") { ReceivedFileActions.showInFinder(scope) }
                    .accessibilityLabel("Show \(scope.count) in Finder")
                Button("Open") { ReceivedFileActions.open(scope) }
                    .disabled(!RecentFiles.canOpen(scope))
                    .help(RecentFiles.canOpen(scope) ? "Open \(scope.count)" : "Some of these files can only be shown in Finder.")
                Button("Copy") { ReceivedFileActions.copy(scope) }
                Button("Share…") {
                    guard let view = shareAnchor.view else { return }
                    NSSharingServicePicker(items: scope.map { $0 as NSURL }).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
                }
                .background(ViewAnchorRepresentable(anchor: shareAnchor))
                Button("Remove from List") { model.remove(scope) }
            }
            .buttonStyle(InkChipButtonStyle())
            .controlSize(.small)
        }
        .task(id: model.current) {
            image = nil
            loaded = false
            guard let url = model.current else { return }
            image = await NotchThumbnails.preview(for: url)
            loaded = true
        }
    }

    private var largeView: some View {
        VStack(spacing: 6) {
            HStack {
                Button { model.large = false } label: {
                    Label("All Files", systemImage: "chevron.left").font(.caption)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to All Files")
                Spacer()
                Text(model.current?.lastPathComponent ?? "")
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Group {
                if let image, let current = model.current {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay(FileDragSource(urls: { model.dragURLs(for: current) }, onClick: {}, onDoubleClick: {
                            if RecentFiles.canOpen([current]) { ReceivedFileActions.open([current]) } else { ReceivedFileActions.showInFinder([current]) }
                        }))
                        .accessibilityLabel(current.lastPathComponent)
                        .accessibilityHint("Shows a large preview")
                } else {
                    Text(loaded ? "No Preview Available" : "")
                        .font(.callout)
                        .foregroundStyle(Ink.muted)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 226)
        }
        .frame(height: 250)
    }
}

/// A received 2FA code or password while it is on the clipboard (ux 2026-12-28): what it is, never the text, the time until
/// Telun clears it, and Clear now. Gone once it is cleared or the user copied something else.
private struct NotchSensitiveClipboardRow: View {
    let arrival: ClipboardArrival
    let actions: AppActions

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let left = arrival.sensitiveRemaining(now: context.date, pasteboardChangeCount: NSPasteboard.general.changeCount) {
                let what = arrival.sensitive == .code ? "Code" : "Password"
                let seconds = Int(left.rounded(.up))
                HStack(spacing: 10) {
                    Image(systemName: "key.fill").foregroundStyle(Ink.muted)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(what) from \(arrival.deviceName)").font(.callout)
                        Text("Ready to paste · clears in \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                            .font(.caption).foregroundStyle(Ink.muted).monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Button("Clear now") { actions.clearSensitiveClipboard() }
                        .buttonStyle(InkChipButtonStyle())
                        .controlSize(.small)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(what) from \(arrival.deviceName) on the clipboard. Clears in \(seconds) seconds.")
                .accessibilityAction(named: "Clear now") { actions.clearSensitiveClipboard() }
            }
        }
    }
}

/// One filmstrip cell: current file outlined, a selected one checked and tinted (never colour alone).
private struct NotchBatchCell: View {
    let url: URL
    let index: Int
    let count: Int
    @ObservedObject var model: NotchOverviewModel
    @State private var thumbnail: NSImage?
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isSelected = model.selected.contains(url)
        let isCurrent = model.current == url
        Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if isSelected { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.28)) }
            }
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(contrast == .increased ? Ink.ink : Ink.muted, lineWidth: 2)
                }
            }
            .overlay(FileDragSource(urls: { model.dragURLs(for: url) }, onClick: {
                let flags = NSEvent.modifierFlags
                if flags.contains(.shift) { model.toggle(url, range: true) }
                else if flags.contains(.command) { model.toggle(url) }
                else { model.current = url }
            }, onDoubleClick: {
                // ux 2026-11-29: a double-click opens, as in Finder; a file that cannot open gets Quick Look.
                model.current = url
                if RecentFiles.canOpen([url]) { ReceivedFileActions.open([url]) } else { model.quickLook(model.batchFiles, at: url) }
            }))
            .overlay(alignment: .bottomTrailing) {
                if isSelected || hovering || !model.selected.isEmpty {
                    Button { model.toggle(url) } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                            .background(Circle().fill(Color.black.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .padding(2)
                    .accessibilityHidden(true)
                }
            }
            .frame(width: 64, height: 64)
            .onHover { hovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(url.lastPathComponent), \(index + 1) of \(count)\(isSelected ? ", selected" : "")")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.current = url; model.quickLook(model.batchFiles, at: url) }
            .accessibilityAction(named: "Quick Look") { model.current = url; model.quickLook(model.batchFiles, at: url) }
            .accessibilityAction(named: isSelected ? "Deselect" : "Select") { model.toggle(url) }
            .accessibilityAction(named: "Show in Finder") { ReceivedFileActions.showInFinder([url]) }
            .task(id: url) { thumbnail = await NotchThumbnails.image(for: url) }
    }
}

/// An AppKit view to anchor a popover (the share picker) on a SwiftUI button.
@MainActor
final class ViewAnchor: ObservableObject {
    weak var view: NSView?
}

private struct ViewAnchorRepresentable: NSViewRepresentable {
    let anchor: ViewAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// The inline preview under the tiles: the file fitted into 260 pt (images, a PDF's first page, a
/// video's poster frame via Quick Look), its name and sender under it. Click opens it; drag it out.
private struct NotchFilePreview: View {
    let file: RecentFile
    let position: Int
    let count: Int
    let onClose: () -> Void
    @State private var image: NSImage?
    @State private var loaded = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .overlay(FileDragSource(url: file.url) { NSWorkspace.shared.open(file.url) })
                            .accessibilityLabel("\(file.name), \(kind)")
                    } else {
                        Text(loaded ? "No Preview Available" : "")
                            .font(.callout)
                            .foregroundStyle(Ink.muted)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Ink.chip, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(6)
                .accessibilityLabel("Close Preview")
            }
            .frame(height: 260)
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous).strokeBorder(Ink.muted, lineWidth: 1)
                }
            }
            Text("\(file.name) · from \(file.from)")
                .font(.caption)
                .foregroundStyle(Ink.muted)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .task(id: file.url) {
            image = nil
            loaded = false
            image = await NotchThumbnails.preview(for: file.url)
            loaded = true
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: "Preview, \(file.name), \(position) of \(count)",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    private var kind: String {
        guard let type = try? file.url.resourceValues(forKeys: [.contentTypeKey]).contentType else { return "file" }
        if type.conforms(to: .pdf) { return "PDF, first page" }
        if type.conforms(to: .movie) { return "video" }
        return "image"
    }
}

/// Notch times: "now", "5m", "3h", "Yesterday", then the weekday ("Tue").
enum NotchTime {
    static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600))h" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }
}
