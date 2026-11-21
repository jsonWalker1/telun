import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Notch island N1 (docs/reskin.md §4.1): the overview opened by a click. Top band at notch level
/// (device left of the camera, state right of it), the device selector, the selected device's
/// commands as tiles, and a footer. Reads only AppState; acts only through AppActions.
@MainActor
final class NotchOverviewModel: ObservableObject {
    @Published var isOpen = false
    /// The inline Quick Look preview of a received file (opened on purpose: Space or "Quick Look").
    @Published var previewURL: URL?
    /// The received files in tile order, and the one under the pointer (Space previews it).
    var files: [URL] = []
    var hoveredURL: URL?

    /// Space toggles the preview, ←/→ browse, Esc closes it; false: not handled here.
    func handleKey(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case 49:
            if previewURL != nil { previewURL = nil } else { previewURL = hoveredURL ?? files.first }
            return previewURL != nil || !files.isEmpty
        case 123, 124:
            guard let current = previewURL, let index = files.firstIndex(of: current) else { return false }
            let next = index + (keyCode == 123 ? -1 : 1)
            if files.indices.contains(next) { previewURL = files[next] }
            return true
        case 53:
            guard previewURL != nil else { return false }
            previewURL = nil
            return true
        default:
            return false
        }
    }
}

struct NotchOverviewView: View {
    @ObservedObject var model: NotchOverviewModel
    @ObservedObject var appState: AppStateStore
    @ObservedObject var selection: DeviceSelection
    @ObservedObject var settings: BridgeySettings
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
    @State private var hoverNotes = false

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
                if connected.count > 1 { selector }
                if let selected {
                    // N5: the player of the phone the music comes from (as in the panel, MD-10).
                    if settings.notchShowsMusic, mediaRemote.deviceID == selected.id, mediaRemote.state.hasSession {
                        MediaRemoteCard(media: mediaRemote)
                    }
                    tiles(for: selected)
                } else {
                    emptyState
                }
                if !state.recentFiles.isEmpty { recentFiles }
                if showsNotifications { notifications }
            }
            .contentShape(Rectangle())
            .contextMenu { backgroundMenu }
            .padding(.horizontal, 22)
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
        .onChange(of: model.isOpen) { open in
            // Telemetry (battery) is sampled only while something shows it.
            actions.panelShows(open ? selected?.id : nil)
            if !open {
                commitClear()
                model.previewURL = nil
            }
        }
        .onChange(of: selection.selectedDeviceID) { _ in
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
                          attention: !state.attentionDevices.isEmpty || state.identityRecovery != nil,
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

    private var emptyState: some View {
        Text(state.attentionDevices.isEmpty ? "No device connected" : "Needs attention")
            .font(.callout)
            .foregroundStyle(Ink.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Recently Received: plain icons like the desktop (Quick Look thumbnails); drag out, click: Finder

    private var recentFiles: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(state.recentFiles) { file in
                    NotchFileTile(file: file, model: model) { actions.removeRecentFiles([file.url]) }
                }
            }
            if let url = model.previewURL, let file = state.recentFiles.first(where: { $0.url == url }) {
                NotchFilePreview(file: file, position: (state.recentFiles.firstIndex(of: file) ?? 0) + 1,
                                 count: state.recentFiles.count) { model.previewURL = nil }
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.previewURL)
        .overlay(alignment: .topTrailing) {
            sectionAction("xmark.circle", label: "Clear Recently Received",
                          help: "Clear Recently Received. The files stay on this Mac.", visible: hoverFiles) {
                actions.removeRecentFiles(nil)
            }
            .offset(y: -20)
        }
        .onHover { hoverFiles = $0 }
        .contextMenu { Button("Clear Recently Received") { actions.removeRecentFiles(nil) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recently Received")
        .accessibilityAction(named: "Clear Recently Received") { actions.removeRecentFiles(nil) }
        .onAppear { model.files = state.recentFiles.map(\.url) }
        .onChange(of: state.recentFiles) { files in
            model.files = files.map(\.url)
            if let url = model.previewURL, !model.files.contains(url) { model.previewURL = nil }
        }
    }

    // MARK: Notifications: the last three (history is opt-in; hidden when off or empty)

    private var notificationItems: [NotificationHistoryItem] {
        Array(state.notificationHistory.sorted { $0.receivedAt > $1.receivedAt }.prefix(3))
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
        .overlay(FileDragSource(url: file.url) { NSWorkspace.shared.activateFileViewerSelecting([file.url]) })
        .onHover { inside in
            hovering = inside
            if inside { model.hoveredURL = file.url } else if model.hoveredURL == file.url { model.hoveredURL = nil }
            // While a preview is open, resting on another tile shows that file (150 ms intent).
            hoverSwitch?.cancel()
            guard inside, model.previewURL != nil, model.previewURL != file.url else { return }
            let work = DispatchWorkItem { if model.hoveredURL == file.url, model.previewURL != nil { model.previewURL = file.url } }
            hoverSwitch = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        .contextMenu {
            Button("Quick Look") { model.previewURL = file.url }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Button("Open") { NSWorkspace.shared.open(file.url) }
            Divider()
            Button("Remove from List", action: onRemove)
        }
        .help("\(file.name) — from \(file.from). Drag it anywhere; click to show it in Finder; press Space to preview.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.name), received from \(file.from), \(file.at.formatted(.relative(presentation: .named)))")
        .accessibilityHint("Drag to move a copy; activate to show in Finder")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
        .accessibilityAction(named: "Quick Look") { model.previewURL = file.url }
        .task(id: file.url) { thumbnail = await NotchThumbnails.image(for: file.url) }
    }
}

/// Quick Look thumbnails for the notch, cached by file URL.
@MainActor
enum NotchThumbnails {
    private static var cache: [URL: NSImage] = [:]

    static func image(for url: URL) async -> NSImage? {
        if let cached = cache[url] { return cached }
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
