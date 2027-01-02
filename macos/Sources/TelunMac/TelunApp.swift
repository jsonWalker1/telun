import AppKit
import Foundation
import SwiftUI

/// The entry point is main.swift: it takes the single-instance lock before anything else (spec 6.2, R-SI2).
struct TelunApp: App {
    @NSApplicationDelegateAdaptor(PhoneURLHandler.self) private var phoneURLHandler
    @StateObject private var discovery: BonjourDiscovery
    @StateObject private var pairing: PairingCoordinator
    @StateObject private var settings: TelunSettings
    /// Phase 2 state model: what the panel shows, projected from the core (docs/ui-state-model.md).
    @StateObject private var appState: AppStateStore
    /// MD-4: which device the user selected in the panel's device list. UI state only.
    @StateObject private var deviceSelection: DeviceSelection
    private let settingsWindow: SettingsWindowController
    /// First-run setup guide in its own window; it opens by itself until it is finished.
    private let setupWindow: SetupWindowController
    /// "How Telun keeps you safe": from the setup guide and from Settings.
    private let securityInfoWindow: SecurityInfoWindowController
    /// NSServices: "Call with Telun" and Finder's "Send to Telun…".
    private let services: TelunServices
    private let globalMediaCommandCenter: GlobalMediaCommandCenter
    /// Reskin N0: the notch island (opt-in).
    private let notchIsland: NotchIslandController
    /// Labs: drop a file on a corner circle (or the notch) to send it.
    private let cornerDrop: CornerDropController

    init() {
        LegacyPreferences.migrateIfNeeded()
        Ink.applyAppearance()
        let settings = TelunSettings()
        _settings = StateObject(wrappedValue: settings)
        let local = LocalDevice.load(name: settings.deviceName)
        let discovery = BonjourDiscovery(local: local)
        _discovery = StateObject(wrappedValue: discovery)
        let pairing = PairingCoordinator(local: local, settings: settings)
        pairing.observe(discovery)
        _pairing = StateObject(wrappedValue: pairing)
        let callServiceProvider = CallServiceProvider { [weak pairing] number in pairing?.sendCallWhenConnected(number) }
        let appState = AppStateStore(pairing: pairing, discovery: discovery, settings: settings)
        _appState = StateObject(wrappedValue: appState)
        let settingsWindow = SettingsWindowController(discovery: discovery, appState: appState, settings: settings,
                                                      actions: PairingActions(pairing: pairing), features: pairing.featureSurfaces)
        self.settingsWindow = settingsWindow
        let setupWindow = SetupWindowController(appState: appState, settings: settings, actions: PairingActions(pairing: pairing))
        self.setupWindow = setupWindow
        let securityInfoWindow = SecurityInfoWindowController(pairing: pairing)
        self.securityInfoWindow = securityInfoWindow
        NotificationCenter.default.addObserver(forName: .telunShowSecurityInfo, object: nil, queue: .main) { _ in
            Task { @MainActor in securityInfoWindow.show() }
        }
        NotificationCenter.default.addObserver(forName: .telunShowSetup, object: nil, queue: .main) { _ in
            Task { @MainActor in setupWindow.show() }
        }
        if !settings.hasCompletedOnboarding {
            DispatchQueue.main.async { setupWindow.show() }
        }
        #if DEBUG
        // Opens Settings on a tab for checking it without the menu bar: post "dev.telun.settings.show"
        // with object "0"…"4" (debug builds only).
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("dev.telun.settings.show"), object: nil, queue: .main) { note in
            let tab = (note.object as? String).flatMap(Int.init).flatMap(SettingsTab.init(rawValue:))
            Task { @MainActor in settingsWindow.show(tab: tab) }
        }
        #endif
        let selection = DeviceSelection()
        _deviceSelection = StateObject(wrappedValue: selection)
        let dragWatcher = FileDragWatcher()
        cornerDrop = CornerDropController(settings: settings, appState: appState, actions: PairingActions(pairing: pairing),
                                          watcher: dragWatcher)
        let island = NotchIslandController(settings: settings, appState: appState, selection: selection,
                                           actions: PairingActions(pairing: pairing), dragWatcher: dragWatcher,
                                           mediaRemote: pairing.mediaRemote, onOpenSettings: settingsWindow.show(tab:))
        notchIsland = island
        pairing.callOverlayDeferredToNotch = { [weak island] in island?.showsCalls ?? false }
        island.onCallSurfaceChanged = { [weak pairing] in pairing?.refreshCallSurface() }
        island.callCalendarNotes = { [weak pairing] call in pairing?.callCalendarNotes(call) ?? (nil, nil) }
        let fileSend = FileSendServiceProvider(pairing: pairing, onOpenSettings: settingsWindow.show)
        services = TelunServices(
            call: callServiceProvider,
            files: fileSend,
            text: TextSendServiceProvider(pairing: pairing, settings: settings)
        )
        NSApplication.shared.servicesProvider = services
        NSUpdateDynamicServices()

        globalMediaCommandCenter = GlobalMediaCommandCenter(mediaRemote: pairing.mediaRemote, mediaController: pairing.mediaController,
                                                            remoteRoutable: { [weak pairing] in pairing?.mediaRemoteRoutable() ?? false },
                                                            record: { [weak pairing] event, outcome in pairing?.recordMediaDiagnostic(event: event, outcome: outcome) })
        phoneURLHandler.configure(onCall: { [weak pairing] number in pairing?.sendCallWhenConnected(number) },
                                  onFiles: { [weak fileSend] urls in fileSend?.send(urls) },
                                  onAppLink: { [weak pairing] link in pairing?.openAppLink(link) })
    }

    var body: some Scene {
        MenuBarExtra {
            TelunPanel(
                appState: appState,
                mediaRemote: pairing.mediaRemote,
                settings: settings,
                deviceSelection: deviceSelection,
                actions: PairingActions(pairing: pairing),
                features: pairing.featureSurfaces,
                onOpenSettings: settingsWindow.show
            )
        } label: {
            // The Thread mark as a template image; the transfer state keeps its arrows.
            let symbol = appState.state.summary.menuBarSymbol
            if symbol == "arrow.up.arrow.down.circle.fill" || symbol == "exclamationmark.triangle.fill" {
                Image(systemName: symbol)
            } else {
                Image(nsImage: TelunMark.menuBarImage(symbol == "link.circle.fill" ? .connected : .off))
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private struct TelunPanel: View {
    @ObservedObject var appState: AppStateStore
    /// MD-10: the player card follows the phone the player belongs to.
    @ObservedObject var mediaRemote: MediaRemoteController
    @ObservedObject var settings: TelunSettings
    @ObservedObject var deviceSelection: DeviceSelection
    let actions: AppActions
    let features: FeatureSurfaces
    let onOpenSettings: () -> Void
    @State private var showingDeviceDetails = false
    /// TLS-30: the attention card's Forget… waits for this confirmation.
    @State private var forgetAttention: DeviceListItem?
    @State private var confirmingIdentityReset = false
    /// MD-4c: telemetry is subscribed only while the panel is actually visible. A MenuBarExtra
    /// window's view can outlive its window, so onChange alone must not resubscribe a closed panel.
    @State private var panelVisible = false

    private var state: AppState { appState.state }

    /// MD-4: every connected peer from the directory. P5: a phone without a TCP session stays listed
    /// (marked Bluetooth-only) while its BLE link is up or its held player waits for the grace.
    private var deviceItems: [DeviceListItem] { state.devices.map(\.item) }

    /// Connected devices, and devices that only need attention (never shown as connected).
    private var connectedItems: [DeviceListItem] { state.connectedDevices.map(\.item) }
    /// PROD-57 / TLN-0037: paired phones that are Disconnected (here or on the phone) or whose Telun is off: listed, never as
    /// Nearby, with Connect when it is a mode.
    private var pausedItems: [DeviceListItem] { deviceItems.filter { !$0.isConnected && !$0.needsAttention && ($0.mode == .disconnected || $0.turnedOff) } }

    @ViewBuilder
    private var pausedDevices: some View {
        PanelSeparator()
        ForEach(pausedItems) { item in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).fontWeight(.semibold).lineLimit(1)
                    Text(item.statusText).font(.caption).foregroundStyle(.secondary)
                    if item.mode == .disconnected {
                        Text("Still paired. Click Connect to use it again.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if item.mode == .disconnected {
                    Button("Connect") { actions.connect(item.deviceID) }
                        .help("Connect to \(item.name)")
                        .accessibilityLabel("Connect to \(item.name)")
                }
            }
            .panelInset()
        }
    }
    private var attentionItems: [DeviceListItem] { state.attentionDevices.map(\.item) }

    /// MD-4b: the selected peer, kept apart from the peer legacy features are routed through.
    private var context: SelectedDeviceContext {
        SelectedDeviceContext.make(
            items: connectedItems,
            selectedDeviceID: deviceSelection.selectedDeviceID,
            routedDeviceID: state.routedDeviceID
        )
    }

    var body: some View {
        MenuBarPanelSurface {
            panelContent
        }
        .onAppear {
            panelVisible = true
            appState.panelVisible(true)
            actions.refreshNotificationAuthorization()
            deviceSelection.reconcile(with: deviceItems)
            showSelectedTelemetry()
        }
        // MD-4c: telemetry is subscribed only while the panel is open, and only for the shown peer.
        .onDisappear {
            panelVisible = false
            appState.panelVisible(false)
            actions.panelShows(nil)
        }
        .onChange(of: isConnected) { _, connected in
            if !connected { showingDeviceDetails = false }
        }
        .onChange(of: deviceItems) {
            deviceSelection.reconcile(with: deviceItems)
            showSelectedTelemetry()
        }
        .onChange(of: deviceSelection.selectedDeviceID) {
            showingDeviceDetails = false
            showSelectedTelemetry()
        }
    }

    /// The panel shows the selected peer's telemetry (nothing when no peer is selected).
    private func showSelectedTelemetry() {
        actions.panelShows(panelVisible ? context.selected?.deviceID : nil)
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Native-menu redesign: the name, the state in words (a triangle only for attention).
            HStack(spacing: 5) {
                Text(ProductName.display).font(.headline)
                Spacer()
                if settings.hasCompletedOnboarding {
                    if headerStatus.0 == .attention {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
                    }
                    Text(headerStatus.1).foregroundStyle(.secondary)
                }
            }
            .frame(height: 28)
            .panelInset()
            .accessibilityElement(children: .combine)

            // A-4: shown during onboarding too, and whatever the connection status is.
            if !state.trustWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TrustWarningList(warnings: state.trustWarnings) { actions.dismissTrustWarning($0) }
                }
                .panelInset()
            }
            if !settings.hasCompletedOnboarding {
                setupPrompt
            } else {
                if !attentionItems.isEmpty { attentionSection }
                Group {
                    if let reason = state.identityRecovery {
                        identityRecoveryCard(reason)
                    }
                    if !state.devicesToPairAgain.isEmpty {
                        pairAgainCard(state.devicesToPairAgain)
                    }
                    ForEach(state.stillPairedThere, id: \.deviceID) { device in
                        stillPairedCard(deviceID: device.deviceID, name: device.name)
                    }
                    switch state.pairingFlow {
                    case let .connecting(name): statusCard(title: "Connecting to \(name)", detail: "Establishing a secure session…", progress: true)
                    case let .failed(message): failureCard(message)
                    case .idle: EmptyView()
                    }
                }
                .panelInset()
                if !connectedItems.isEmpty { deviceShell }
                if !pausedItems.isEmpty { pausedDevices }
                // Code review 2026-12-28: the countdown and Clear now also with the notch off.
                if let arrival = state.clipboardArrival, arrival.sensitive != nil {
                    SensitiveClipboardRow(arrival: arrival, actions: actions).panelInset()
                }
                if !state.recentFiles.isEmpty { recentFilesSection }
                // Nearby with "Looking for phones…" only until a phone is paired; after that it shows when it lists
                // anyone (discovery always runs, it also finds the paired phones). A new phone: Pair New Phone….
                if state.trustedDeviceIDs.isEmpty || !nearbyPeers.isEmpty { nearbyDevices }
                // MD-7: handoff cards from every peer, each naming its sender - also after the
                // sender disconnected (opening a link or a book needs no connection).
                QuickActionsPanel(actions: features.quickActions)
                    .panelInset()
            }

            PanelSeparator()
            if state.fileTransferCount > 0 {
                FileTransfersSummaryButton(count: state.fileTransferCount) {
                    actions.showFileTransfers()
                }
            }
            // The footer as menu rows, with their shortcuts.
            Button(action: onOpenSettings) { footerRow("Settings…", shortcut: "⌘,") }
                .buttonStyle(PanelRowButtonStyle())
                .keyboardShortcut(",", modifiers: .command)
            // QR Pairing v1 (§10.3): the entry for a new pairing.
            Button { actions.showQrPairing(repair: nil) } label: { footerRow("Pair New Phone…", shortcut: nil) }
                .buttonStyle(PanelRowButtonStyle())
                .disabled(state.identityRecovery != nil)
            PanelSeparator()
            Button { NSApplication.shared.terminate(nil) } label: { footerRow("Quit \(ProductName.display)", shortcut: "⌘Q") }
                .buttonStyle(PanelRowButtonStyle())
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    /// Files from phones, newest first: drag one out to Finder, Mail, Slack…; a click shows it in Finder.
    private var recentFilesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelSeparator()
            PanelSectionHeader(title: "Recently Received")
            // The panel stays short: the newest five (the notch shows them all, in batches).
            ForEach(state.recentFiles.prefix(5)) { file in
                Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                            .resizable()
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.name).lineLimit(1).truncationMode(.middle)
                            Text("\(file.from) · \(file.at.formatted(.relative(presentation: .named)))")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(PanelRowButtonStyle(minHeight: 36))
                .onDrag { NSItemProvider(contentsOf: file.url) ?? NSItemProvider() }
                .help("Drag to use it anywhere; click to show it in Finder")
                .accessibilityLabel("\(file.name), from \(file.from)")
                .accessibilityHint("Shows the file in Finder; you can also drag it")
            }
        }
    }

    private func footerRow(_ title: String, shortcut: String?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let shortcut { Text(shortcut).foregroundStyle(.secondary) }
        }
    }

    /// Any peer connected (peer-centric: no single "connected device"); attention items are not.
    private var isConnected: Bool { state.summary.isConnected }

    private var headerStatus: (InkStatus, String) {
        DeviceBand.status(connected: connectedItems.count,
                          attention: !attentionItems.isEmpty || state.identityRecovery != nil || !state.trustWarnings.isEmpty,
                          connecting: { if case .connecting = state.pairingFlow { return true }; return false }())
    }

    /// MD-4b device-centric shell: the peers, the selected peer's card, and where legacy
    /// single-peer features currently go. The selected peer never shows another peer's state.
    @ViewBuilder
    private var deviceShell: some View {
        if connectedItems.count > 1 && !showingDeviceDetails {
            PanelSectionHeader(title: "Devices")
            DeviceListSection(items: connectedItems, selection: deviceSelection)
            PanelSeparator()
        }

        if let selected = context.selected {
            if showingDeviceDetails {
                deviceDetailsView(device: selected)
            } else {
                connectedCard(device: selected, legacy: context.legacyFeaturesApply)
            }
        } else {
            Text("Select a device to see it and act on it.")
                .font(.subheadline).foregroundStyle(.secondary).panelInset()
        }
        if state.macRinging {
            Button { actions.stopLocalRinging() } label: { Label("Silence this Mac", systemImage: "speaker.slash") }
                .buttonStyle(.bordered).controlSize(.small).panelInset().padding(.vertical, 4)
        }
        if let routed = context.legacyFeaturesUseOtherPeer {
            legacyRoutingRow(routed: routed, selected: context.selected).panelInset().padding(.vertical, 4)
        }
    }

    /// Explains the compatibility routing of features that are not multi-device yet, and offers the
    /// explicit switch (`setPreferredDevice`). Selection and routing stay separate.
    private func legacyRoutingRow(routed: DeviceListItem, selected: DeviceListItem?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Files, media, calls, links and screen share currently use \(routed.name).")
                .font(.caption).foregroundStyle(.secondary)
            if let selected {
                Button("Use \(selected.name) for these features") { settings.setPreferredDevice(selected.deviceID) }
                    .buttonStyle(.bordered).controlSize(.small)
                if state.fileTransferActive {
                    Text("Switching stops the file transfer in progress.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// A warning keeps the orange triangle; the words stay Ink.
    private func statusLine(_ line: DeviceConnectionStatus.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if line.tone == .warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
            }
            Text(line.text).foregroundStyle(line.tone == .warning ? Color.primary : Color.secondary)
        }
        .font(.caption)
        .lineLimit(2)
    }

    @ViewBuilder
    /// The selected peer's card. Its identity comes from the directory; `legacy` sections (state of
    /// features that still use the routed peer) appear only when this peer IS the routed peer.
    private func connectedCard(device: DeviceListItem, legacy routedLegacy: Bool) -> some View {
        // BLE CONTROL PLANE: a phone reachable only over Bluetooth keeps its whole card (nothing disappears).
        let legacy = routedLegacy || device.bluetoothOnly
        // MD-4c: telemetry is this peer's own (per-device), shown whether or not it is routed.
        let deviceState = state.device(device.deviceID)
        VStack(alignment: .leading, spacing: 0) {
            // The device as one row, like the Wi-Fi / Bluetooth menus: the accent circle when
            // connected over Wi-Fi, an outlined one over Bluetooth only. Details behind the chevron.
            Button { showingDeviceDetails = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: device.systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(device.bluetoothOnly ? Color.primary : Color.white)
                        .frame(width: 26, height: 26)
                        .background(device.bluetoothOnly ? Color.clear : Color.accentColor, in: Circle())
                        .overlay { if device.bluetoothOnly { Circle().strokeBorder(.secondary, lineWidth: 1.4) } }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name).fontWeight(.semibold).lineLimit(1)
                        if let deviceState {
                            Text(DeviceBand.statusLine(deviceState)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(PanelRowButtonStyle(minHeight: 40))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(deviceState.map(DeviceBand.accessibilityLabel) ?? device.name)
            .accessibilityHint("\(device.name) details")

            if legacy, let call = state.remoteCall {
                PanelSeparator()
                PanelSectionHeader(title: remoteCallStatusTitle(call.type))
                VStack(alignment: .leading, spacing: 6) {
                    Text(call.caller.isEmpty ? call.applicationName : call.caller)
                        .font(.title3).fontWeight(.semibold).lineLimit(2)
                    if !call.detail.isEmpty && call.detail != call.caller {
                        Text(call.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !call.actions.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(call.actions.prefix(3))) { action in
                                // Decision 11: answer green, end red, the rest native bordered.
                                Button(action.title) { actions.callAction(action) }
                                    .buttonStyle(.borderedProminent)
                                    .tint(NotchCall.isAnswer(action.title) ? Color(nsColor: .systemGreen)
                                          : NotchCall.isEnd(action.title) ? Color(nsColor: .systemRed) : Color.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .disabled(call.actionSent) // CALL-1: one action per call state
                            }
                        }
                    } else {
                        Text("Use the phone to control this call.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelInset()
                .padding(.vertical, 4)
            }

            // MD-10: the player belongs to the phone it came from, not to the routed peer.
            // The player section only when there is a player (no empty section, no double separator).
            if mediaRemote.deviceID == device.deviceID, mediaRemote.state.hasSession || deviceState?.transport?.media != nil {
                PanelSeparator()
                VStack(alignment: .leading, spacing: 4) {
                    MediaRemoteCard(media: mediaRemote)
                    // P5: whether the shown state is live on the path in use, or only the last known one.
                    if let media = deviceState?.transport?.media {
                        statusLine(media)
                    }
                }
                .panelInset()
            }

            if !(deviceState?.commands ?? []).isEmpty { PanelSeparator() }
            LazyVGrid(columns: quickActionColumns, spacing: 8) {
                // MD-5/6/7: clipboard, files and links go to this peer, whichever peer legacy features
                // use; MD-3/4b: Ping and Find act on this peer itself. The model decides which show.
                ForEach(deviceState?.commands ?? [], id: \.self) { command in
                    let look = commandLook(command, deviceName: device.name)
                    actionButton(look.title, icon: look.icon, label: look.help,
                                 active: command == .bluetoothOnly && device.mode == .bluetoothOnly) { actions.perform(command, on: device.deviceID) }
                        .help(look.help)
                }
            }
            .padding(.horizontal, PanelMetrics.inset - 4)
            VStack(alignment: .leading, spacing: 4) {
            if deviceState?.quickActionsTurnedOff == true {
                Text("Quick actions are turned off in Settings on one of your devices.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let note = deviceState?.bluetoothNote {
                Label(note, systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // One notice line, the newest kind first.
            if let notice = cardNotice(legacy: legacy, deviceID: device.deviceID) {
                Label(notice.text, systemImage: notice.icon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let prompt = state.notificationPrompt {
                Button { actions.enableNotifications() } label: {
                    Label(
                        prompt == .openSettings ? "Open notification settings" : "Enable Mac notifications",
                        systemImage: "bell.badge"
                    )
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            }
            .panelInset()
            .padding(.top, 4)
        }
    }

    private func cardNotice(legacy: Bool, deviceID: String) -> (text: String, icon: String)? {
        if let failure = state.notices.files, failure.deviceID == deviceID {
            return (failure.text, "exclamationmark.circle")
        }
        if let status = state.notices.clipboard {
            return (status, status.hasPrefix("Delivered") ? "checkmark.circle" : "clock")
        }
        if legacy, let status = state.notices.call {
            return (status, status == "Call started on Android" ? "phone" : "phone.badge.clock")
        }
        if let status = state.notices.ping {
            return (status, status.hasPrefix("Ping delivered") ? "checkmark.circle" : "wave.3.right")
        }
        return nil
    }

    /// The setup guide has its own window; the panel only points to it while it is unfinished.
    private var setupPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Finish setting up \(ProductName.display)", systemImage: "link.circle.fill").font(.headline)
            Text("A few steps explain each permission and connect your phone.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Continue setup") { NotificationCenter.default.post(name: .telunShowSetup, object: nil) }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelInset()
        .padding(.vertical, 6)
    }

    private func commandLook(_ command: DeviceCommand, deviceName: String) -> (title: String, icon: String, help: String) {
        command.look(deviceName: deviceName)
    }


    /// A Control-Center-style round action; the same commands, symbols and labels as the notch.
    private func actionButton(_ title: String, icon: String, label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        PanelRoundAction(title: title.replacingOccurrences(of: "…", with: ""), symbol: icon, label: label,
                         active: active || icon == "stop.circle", action: action)
            .accessibilityValue(icon == "dot.radiowaves.left.and.right" ? (active ? "On" : "Off") : "")
    }

    /// MD-4c: details of the selected peer's own telemetry.
    @ViewBuilder
    private func deviceDetailsView(device: DeviceListItem) -> some View {
        let deviceState = state.device(device.deviceID)
        Button { showingDeviceDetails = false } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.caption.weight(.semibold))
                Text(device.name).fontWeight(.semibold).lineLimit(1)
            }
        }
        .buttonStyle(PanelRowButtonStyle())
        .accessibilityLabel("Back from \(device.name) details")
        PanelSeparator()
        VStack(alignment: .leading, spacing: 12) {

            // Moved here from the card: the full transport detail and the battery.
            VStack(alignment: .leading, spacing: 4) {
                Text("Connection").font(.subheadline.weight(.semibold))
                if !device.detail.isEmpty {
                    Text(device.detail).font(.caption).foregroundStyle(.secondary)
                }
                if let status = deviceState?.transport {
                    statusLine(status.tcp)
                    if let ble = status.ble { statusLine(ble) }
                } else {
                    Text(device.statusText).font(.caption).foregroundStyle(.secondary)
                }
                if let battery = deviceState?.battery, !battery.isOff {
                    if let battery = battery.current {
                        Label("\(battery.level)%\(battery.isCharging ? " · Charging" : "")",
                              systemImage: battery.isCharging ? "battery.100percent.bolt" : batterySymbol(battery.level))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Waiting for battery status…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let storage = deviceState?.storage, !storage.isOff {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Storage").font(.subheadline.weight(.semibold))
                    if let storage = storage.current {
                        ProgressView(value: Double(storage.usedBytes), total: Double(max(storage.totalBytes, 1)))
                        Text("\(formattedByteCount(storage.usedBytes)) used of \(formattedByteCount(storage.totalBytes))")
                            .font(.caption)
                        Text("\(formattedByteCount(max(storage.totalBytes - storage.usedBytes, 0))) available")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Waiting for storage status…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let memory = deviceState?.memory, !memory.isOff {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Memory").font(.subheadline.weight(.semibold))
                    if let memory = memory.current {
                        ProgressView(value: Double(memory.usedBytes), total: Double(max(memory.totalBytes, 1)))
                        Text("\(formattedByteCount(memory.usedBytes)) used of \(formattedByteCount(memory.totalBytes))")
                            .font(.caption)
                        Text("\(formattedByteCount(max(memory.totalBytes - memory.usedBytes, 0))) free")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Waiting for memory status…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let cpu = deviceState?.cpu, !cpu.isOff {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CPU").font(.subheadline.weight(.semibold))
                    switch cpu.current {
                    case .available(let percent):
                        ProgressView(value: Double(percent), total: 100)
                        Text("\(percent)%").font(.caption)
                    case .unavailable:
                        Text("Not available on this device").font(.caption).foregroundStyle(.secondary)
                    case nil:
                        Text("Waiting for CPU status…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let temperature = deviceState?.temperature, !temperature.isOff {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Temperature").font(.subheadline.weight(.semibold))
                    switch temperature.current {
                    case .known(let thermalState, let celsius):
                        let (label, _) = thermalDisplayLabel(thermalState)
                        Text(celsius.map { "\($0)°C" } ?? label).font(.caption)
                        if celsius != nil {
                            Text(label).font(.caption).foregroundStyle(.secondary)
                        }
                    case .unavailable:
                        Text("Not available on this device").font(.caption).foregroundStyle(.secondary)
                    case nil:
                        Text("Waiting for temperature status…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

        }
        .panelInset()
        // PROD-57: the connection mode; Disconnect also over Bluetooth (the way back is Connect, never hidden).
        PanelSeparator()
        Picker("Connection", selection: Binding(get: { device.mode }, set: { actions.setConnectionMode($0, for: device.deviceID) })) {
            Text("Automatic").tag(ConnectionMode.automatic)
            Text("Bluetooth Only").tag(ConnectionMode.bluetoothOnly)
            Text("Disconnected").tag(ConnectionMode.disconnected)
        }
        .pickerStyle(.menu)
        .panelInset()
        Button { actions.disconnect(device.deviceID) } label: { Text("Disconnect") }
            .buttonStyle(PanelRowButtonStyle())
            .disabled((state.routedDeviceID == device.deviceID) && state.fileTransferActive)
            .help(state.fileTransferActive ? "Wait for the file transfer to finish" : "Disconnect \(device.name)")
    }

    private func formattedByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Discovered devices that are neither connected nor listed under Needs attention.
    private var nearbyPeers: [DiscoveredPeer] { state.nearby }

    @ViewBuilder
    private var nearbyDevices: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !connectedItems.isEmpty { PanelSeparator() }
            PanelSectionHeader(title: "Nearby")
            if nearbyPeers.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Looking for phones…")
                        Text("Keep both devices on the same Wi‑Fi network.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .panelInset()
                .padding(.vertical, 6)
            } else {
                ForEach(nearbyPeers) { peer in
                    Button {
                        actions.pair(peer)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "smartphone")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 26, height: 26)
                                .background(Color.primary.opacity(0.10), in: Circle())
                            VStack(alignment: .leading, spacing: 1) {
                                Text(peer.deviceNameHint).lineLimit(1)
                                Text(peer.deviceIDHint.map(state.trustedDeviceIDs.contains) == true ? "Paired · click to reconnect" : "Click to pair")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(PanelRowButtonStyle(minHeight: 40))
                    // Without its own key this Mac cannot pair or reconnect (the recovery card explains).
                    .disabled(state.identityRecovery != nil)
                    .help(state.identityRecovery != nil ? "Reset this Mac's identity first." : "")
                }
            }
        }
    }

    /// Devices that are not connected and need the user (never shown as connected, never hidden).
    private var attentionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelSectionHeader(title: "Needs Attention")
            ForEach(attentionItems) { item in
                VStack(alignment: .leading, spacing: 6) {
                    // TLS-30 (ux 2026-12-13): a guess (refused connections) looks quieter than a fact: another shape, not only another colour.
                    let symbol = item.isHint ? "questionmark.circle" : "exclamationmark.triangle.fill"
                    let tint = item.isHint ? Color.secondary : Color(nsColor: .systemOrange)
                    HStack(spacing: 10) {
                        Image(systemName: symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(tint)
                            .frame(width: 26, height: 26)
                            .background(tint.opacity(0.18), in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).lineLimit(1)
                            Label { Text(item.statusText) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
                                .font(.caption)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.name), \(item.statusText.lowercased())")
                    Text(item.attentionDetail(canRepair: state.device(item.deviceID)?.canRepair == true))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // A blocked device is never offered Forget here: anyone on the network can cause that mark (and a refusal, for the hint).
                    // TLS-30: Forget only after the device said so over its own authenticated session.
                    // QR R2: a hint may show the local Re-pair entry of a pinned phone, never open it itself.
                    HStack(spacing: 8) {
                        if state.device(item.deviceID)?.canRepair == true {
                            Button("Re-pair \(item.name)…") { actions.showQrPairing(repair: item.deviceID) }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        if item.forgotThisMac {
                            Button("Forget…") { forgetAttention = item }
                                .buttonStyle(.bordered).controlSize(.small)
                                .accessibilityLabel("Forget \(item.name)")
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelInset()
                .padding(.vertical, 4)
            }
            PanelSeparator()
        }
        .alert("Forget “\(forgetAttention?.name ?? "")”?",
               isPresented: Binding(get: { forgetAttention != nil }, set: { if !$0 { forgetAttention = nil } }),
               presenting: forgetAttention) { item in
            Button("Forget", role: .destructive) { actions.forget(item.deviceID) }
            // Return never forgets: Cancel is the default button.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { item in
            Text("This Mac stops connecting to \(item.name) and deletes its settings. To use them together again, pair them again.")
        }
    }

    /// The device still has an old pairing with this Mac: nothing happens here until it is forgotten there.
    private func stillPairedCard(deviceID: String, name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Waiting for \(name)").fontWeight(.medium)
            Text("\(name) still lists this Mac. To pair them, click Pair New Phone… and scan the code with \(name).")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    /// After Reset Identity: which devices to pair again (names only, kept in memory).
    private func pairAgainCard(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pair your devices again").fontWeight(.medium)
            Text("Pair \(names.joined(separator: ", ")) again: click Pair New Phone… and scan the code with each phone.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Done") { actions.dismissPairAgain() }.buttonStyle(.bordered).controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func statusCard(title: String, detail: String, progress: Bool) -> some View {
        HStack(spacing: 12) {
            if progress { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    /// Shown only while this Mac's own key is lost or unusable (never because of a peer).
    private func identityRecoveryCard(_ reason: MacIdentity.Status) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text("Pair your devices again") } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
            }
                .fontWeight(.medium)
                .accessibilityAddTraits(.isHeader)
            Text("\(ProductName.display) on this Mac can no longer recognise your devices. To keep them safe, each one needs to be paired again with a code.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Start Over…") { confirmingIdentityReset = true }.buttonStyle(.borderedProminent).controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .alert("Forget all devices on this Mac?", isPresented: $confirmingIdentityReset) {
            Button("Forget All Devices", role: .destructive) { actions.resetIdentity() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They can't connect to this Mac now anyway. Next, you pair each one again with a code.")
        }
    }

    private func failureCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Couldn’t connect", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(message).font(.caption).foregroundStyle(.secondary)
            HStack {
                if message.contains("Local Network") {
                    Button("Open Local Network Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
                    }
                }
                Button("Dismiss") { actions.dismissFailure() }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func batterySymbol(_ level: Int) -> String {
        switch level {
        case 76...100: "battery.100percent"
        case 51...75: "battery.75percent"
        case 26...50: "battery.50percent"
        case 1...25: "battery.25percent"
        default: "battery.0percent"
        }
    }

    private var quickActionColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
    }
}

@MainActor
private final class SettingsWindowController {
    private let discovery: BonjourDiscovery
    private let appState: AppStateStore
    private let settings: TelunSettings
    private let actions: AppActions
    private let features: FeatureSurfaces
    private var window: NSWindow?

    init(discovery: BonjourDiscovery, appState: AppStateStore, settings: TelunSettings, actions: AppActions,
         features: FeatureSurfaces) {
        self.discovery = discovery
        self.appState = appState
        self.settings = settings
        self.actions = actions
        self.features = features
    }

    /// M3: a native tabbed settings window (toolbar tabs, like System apps); one instance, the
    /// title follows the tab, the last tab and the position are remembered.
    func show() { show(tab: nil) }

    func show(tab: SettingsTab?) {
        if window == nil {
            let tabs = SettingsTabsController()
            for tab in SettingsTab.allCases {
                let content = SettingsView(tab: tab, discovery: discovery, appState: appState, settings: settings,
                                           actions: actions, features: features)
                let controller = NSHostingController(rootView: content)
                controller.title = tab.title
                let item = NSTabViewItem(viewController: controller)
                item.label = tab.title
                item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
                tabs.addTabViewItem(item)
            }
            tabs.tabStyle = .toolbar
            tabs.canPropagateSelectedChildViewControllerTitle = true
            tabs.selectedTabViewItemIndex = SettingsTab.remembered.rawValue
            let created = NSWindow(contentViewController: tabs)
            Ink.darkWindow(created)
            // Settings windows have no minimize (HIG); the tabs are fixed width, long panes scroll.
            created.styleMask = [.titled, .closable]
            created.setContentSize(NSSize(width: 640, height: 600))
            created.isReleasedWhenClosed = false
            created.setFrameAutosaveName("TelunSettingsWindow")
            if created.frame.origin == .zero { created.center() }
            window = created
        }
        if let tab, let tabs = window?.contentViewController as? NSTabViewController {
            tabs.selectedTabViewItemIndex = tab.rawValue
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

enum SettingsTab: Int, CaseIterable {
    case general, devices, features, privacy, labs

    var title: String {
        switch self {
        case .general: "General"
        case .devices: "Devices"
        case .features: "Features"
        case .privacy: "Privacy"
        case .labs: "Labs"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .devices: "laptopcomputer.and.iphone"
        case .features: "switch.2"
        case .privacy: "hand.raised"
        case .labs: "flask"
        }
    }

    static let defaultsKey = "settings.window.tab"

    static var remembered: SettingsTab {
        SettingsTab(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .general
    }
}

/// Remembers the selected tab across launches.
private final class SettingsTabsController: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        UserDefaults.standard.set(selectedTabViewItemIndex, forKey: SettingsTab.defaultsKey)
    }
}

private struct SettingsView: View {
    let tab: SettingsTab
    @ObservedObject var discovery: BonjourDiscovery
    @ObservedObject var appState: AppStateStore
    @ObservedObject var settings: TelunSettings
    let actions: AppActions
    let features: FeatureSurfaces
    @State private var editedName = ""
    @FocusState private var nameFocused: Bool
    @State private var forgetTarget: PairedDevice?
    @State private var photosDenied = false
    @State private var selectedDeviceID: String?
    @State private var phoneLinkStatus: String?
    @State private var launcherStatus: String?
    @State private var showingHistory = false

    private var state: AppState { appState.state }

    var body: some View {
        Group {
            switch tab {
            case .general: Form { general }.formStyle(.grouped)
            case .devices: devices
            case .features: Form { featureSections }.formStyle(.grouped)
            case .privacy: Form { privacy }.formStyle(.grouped)
            case .labs: Form { labs }.formStyle(.grouped)
            }
        }
        .frame(width: 640, height: 560)
        .onAppear {
            editedName = settings.deviceName
            actions.refreshNotificationAuthorization()
            settings.refreshLoginItemStatus()
        }
        .alert("Forget “\(forgetTarget?.name ?? "")”?",
               isPresented: Binding(get: { forgetTarget != nil }, set: { if !$0 { forgetTarget = nil } }),
               presenting: forgetTarget) { device in
            Button("Forget", role: .destructive) { actions.forget(device.id) }
            // Return never forgets: Cancel is the default button.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { device in
            Text("This Mac stops connecting to \(device.name) and deletes its settings. \(device.name) keeps listing this Mac until you forget it there too. To use them together again, pair them again.")
        }
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        Section("This Mac") {
            TextField("Name", text: $editedName)
                .focused($nameFocused)
                .onSubmit(saveName)
                .onChange(of: nameFocused) { _, focused in if !focused { saveName() } }
            Toggle(isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Launch at login")
                    Text("\(ProductName.display) starts when you log in, so your phone connects without opening it first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if let message = settings.loginItemMessage { Text(message).font(.caption).foregroundStyle(.red) }
        }
        Section("Setup") {
            Toggle(isOn: Binding(get: { settings.bleTransportEnabled }, set: { actions.setBleTransportEnabled($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bluetooth link")
                    Text("Keeps your phone connected without shared Wi-Fi. It is one more way for a device within a few metres to try to reach \(ProductName.display); it uses the same pairing as Wi-Fi. Off until you turn it on.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent {
                Button("Read") { NotificationCenter.default.post(name: .telunShowSecurityInfo, object: nil) }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(SecurityInfoCopy.link)
                    Text("What the key, pairing, the network and Bluetooth do, in plain words, and what \(ProductName.display) does not cover.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent {
                Button("Open guide") {
                    settings.reopenOnboarding()
                    NotificationCenter.default.post(name: .telunShowSetup, object: nil)
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Setup guide")
                    Text("Walks through notifications, Bluetooth, pairing, remote control, the notch and Phone & Messages again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Section("Files and photos") {
            folderRow("Received files", path: settings.receiveFolderPath) { settings.chooseReceiveFolder() }
            Picker("Save synced photos to", selection: Binding(
                get: { settings.syncDestination },
                set: { settings.setSyncDestination($0) }
            )) {
                ForEach(PhotoSyncDestination.allCases) { destination in
                    Text(destination.title).tag(destination)
                }
            }
            if settings.syncDestination.savesToFolder {
                folderRow("Synced photos & videos", path: settings.syncFolderPath) { settings.chooseSyncFolder() }
            }
        }
        Section("Phone links") {
            if handlesPhoneLinks {
                Label("\(ProductName.display) opens phone links", systemImage: "checkmark")
            } else {
                Text("Make \(ProductName.display) handle tel: links from browsers and other Mac applications. The browser still asks before opening it.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Use \(ProductName.display) for phone links") { makeDefaultPhoneLinkHandler() }
            }
            if let phoneLinkStatus {
                Text(phoneLinkStatus)
                    .font(.caption)
                    .foregroundStyle(phoneLinkStatus.hasPrefix("Could not") ? .red : .secondary)
            }
        }
        ShortcutSettingsView(shortcuts: features.shortcuts)
        Section {} footer: {
            Text("\(ProductName.display) \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveName() {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != settings.deviceName else { return }
        settings.setDeviceName(trimmed)
        actions.announceDeviceName(settings.deviceName)
        discovery.updateDeviceName(settings.deviceName)
        editedName = settings.deviceName
    }

    private func folderRow(_ title: String, path: String, choose: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button("Choose…", action: choose)
            }
        }
    }

    private var handlesPhoneLinks: Bool {
        guard let url = URL(string: "tel:1"), let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: handler)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    // MARK: Devices: a list beside the selected device's detail

    /// Unresolved trust operations (a failed Forget) are shown where the user acted, above the device list.
    private var devices: some View {
        VStack(spacing: 0) {
            if !state.trustWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TrustWarningList(warnings: state.trustWarnings) { actions.dismissTrustWarning($0) }
                }
                .padding(.horizontal, 16).padding(.top, 8)
                Divider()
            }
            devicesBody
        }
    }

    private var devicesBody: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button("Pair New Phone…") { actions.showQrPairing(repair: nil) }
                    .disabled(state.identityRecovery != nil)
                if state.identityRecovery != nil {
                    Text("Finish setting up this Mac again first.").font(.caption).foregroundStyle(.secondary)
                }
                List(state.pairedDevices, selection: $selectedDeviceID) { device in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).lineLimit(1)
                        Text(state.device(device.id)?.item.statusText ?? "Not connected")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(device.id)
                    .accessibilityElement(children: .combine)
                }
                .listStyle(.sidebar)
            }
            .padding(12)
            .frame(width: 220)
            Divider()
            Group {
                if let device = state.pairedDevices.first(where: { $0.id == selectedDeviceID }) ?? state.pairedDevices.first {
                    deviceDetail(device)
                } else {
                    Text("No paired devices").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Which Mac the phone's alerts go to, and the setting the phone owns (OD-29): changes are requests the phone answers.
    private func phoneAlertsSection(_ alerts: PhoneAlertsInfo, device: PairedDevice) -> some View {
        Section("Phone alerts") {
            Text(alerts.here ? PhoneAlertsText.here(reason: alerts.reason) : PhoneAlertsText.elsewhere)
                .font(.caption).foregroundStyle(.secondary)
            Toggle(isOn: Binding(
                get: { alerts.auto ?? true },
                set: { actions.setPhoneAutoSwitching($0, phone: device.id) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Choose Mac automatically")
                    Text(PhoneAlertsText.autoCaption).font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(alerts.request == .waiting)
            if let status = PhoneAlertsText.status(alerts.request) {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            if !alerts.here {
                Button("Send alerts here") { actions.sendAlertsHere(phone: device.id) }
                    .disabled(alerts.request == .waiting)
            }
        }
    }

    private func deviceDetail(_ device: PairedDevice) -> some View {
        Form {
            Section {
                Text("Choose what this Mac may use with \(device.name).")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(TelunFeature.allCases) { feature in featureToggle(feature, device: device) }
            } header: {
                Text(device.name)
            }
            if let alerts = state.phoneAlerts[device.id] { phoneAlertsSection(alerts, device: device) }
            Section {
                if device.canRepair {
                    Button("Re-pair \(device.name)…") { actions.showQrPairing(repair: device.id) }
                } else {
                    Text(device.isMacPin
                         ? "\(device.name) can't be re-paired in this version."
                         : "To pair \(device.name) again, forget it here, then pair it as a new phone.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Forget…", role: .destructive) { forgetTarget = device }
            }
        }
        .formStyle(.grouped)
    }

    /// The effective state of both sides at the switch: off here for all devices, or off on the device.
    private func featureToggle(_ feature: TelunFeature, device: PairedDevice) -> some View {
        let globallyOff = settings.globalFeatures[feature] == false
        let binding = Binding<Bool>(
            get: { !globallyOff && !device.offRemotely.contains(feature) && settings.deviceFeatures[device.id]?[feature] != false },
            set: {
                settings.setForDevice(device.id, feature: feature, enabled: $0)
                if feature == .findDevice && !$0 { actions.stopFinding(device.id) }
            }
        )
        let remotelyOff = device.offRemotely.contains(feature)
        let caption = globallyOff ? "Turned off in Features" : remotelyOff ? "Off on \(device.name)" : nil
        return Toggle(isOn: binding) {
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title)
                Text(caption ?? feature.settingsSubtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(globallyOff || remotelyOff)
        .accessibilityElement(children: .combine)
    }

    // MARK: Features: one switch per feature, its options right under it

    @ViewBuilder private var featureSections: some View {
        Section {
            Text("Turn a feature off here to turn it off with every paired device. To turn it off with one device, use Devices.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            globalToggle(.notifications)
            if settings.globalFeatures[.notifications] != false && !state.notificationsAuthorized {
                Text("Mac notifications are off for \(ProductName.display).").font(.caption).foregroundStyle(.secondary)
                Button(state.notificationPermissionDetermined ? "Open notification settings" : "Enable Mac notifications") {
                    actions.enableNotifications()
                }
            }
        }
        NotificationActionSettingsView(actions: features.notificationActions)
        Section { globalToggle(.calls) }
        CallAppSettingsView(calls: features.callApps, notificationApps: features.notificationActions,
                            changed: { actions.applyCallAppVisibility() })
        Section { globalToggle(.media) }
        MediaSettingsView(media: features.mediaController)
        Section {
            globalToggle(.files)
            Toggle(isOn: Binding(
                get: { settings.macToMacFilesEnabled },
                set: { settings.setMacToMacFilesEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Allow file transfers with other Macs")
                    Text("Off by default. Android devices are not affected.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { settings.suggestWorkingFile },
                set: { settings.setSuggestWorkingFile($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Suggest the file you're working on")
                    Text("Shown only on this Mac. Nothing is sent until you click Send.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { settings.groupReceivedFiles },
                set: { settings.setGroupReceivedFiles($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Group files received together")
                    Text("Photos and files that arrive together appear as one stack in the notch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { settings.addReceivedToPhotos },
                set: { on in
                    guard on else { settings.setAddReceivedToPhotos(false); return }
                    // Asked when switched on, not on the first photo; a refusal turns it back off.
                    PhotosImport.requestAccess { granted in
                        photosDenied = !granted
                        settings.setAddReceivedToPhotos(granted)
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Add received photos and videos to Photos")
                    Text("Photos and videos sent from your phone are also added to your Photos library. The files stay in Downloads ▸ Telun. If iCloud Photos is on, they sync to your other devices.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if photosDenied {
                Text("\(ProductName.display) can't add to Photos. Allow it in System Settings ▸ Privacy & Security ▸ Photos.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open System Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
                }
            }
        }
        Section("More") {
            ForEach(TelunFeature.allCases.filter { ![.notifications, .calls, .media, .files].contains($0) && !Self.labsFeatures.contains($0) }) { feature in
                globalToggle(feature)
            }
            // REL-29: screen sharing is Labs only (a test build), not in the release.
            if LabsBuild.enabled {
                Toggle(isOn: Binding(get: { settings.screenShareEnabled }, set: { settings.setScreenShareEnabled($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Screen sharing")
                        Text("Show your phone's screen on this Mac.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    static let labsFeatures: Set<TelunFeature> = [.remoteScreenShare]

    private func globalToggle(_ feature: TelunFeature) -> some View {
        // Off on every paired device (the other side turned it off): the switch still shows and changes THIS side's setting, with who is off in the
        // caption. It must stay usable: both sides can be off by default, and a switch that waits for the other one never turns on.
        let devices = state.pairedDevices
        let remotelyOff = !devices.isEmpty && devices.allSatisfy { $0.offRemotely.contains(feature) }
        return Toggle(isOn: Binding(
            get: { settings.globalFeatures[feature] != false },
            set: {
                settings.setGlobal(feature, enabled: $0)
                if feature == .findDevice && !$0 { actions.stopFinding(nil) }
            }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title)
                Text(remotelyOff ? "Off on \(devices.map(\.name).joined(separator: ", ")). Turn it on there too." : feature.settingsSubtitle)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Privacy

    @ViewBuilder private var privacy: some View {
        Section("Notification history") {
            Toggle("Keep a private local history", isOn: Binding(
                get: { settings.notificationHistoryEnabled },
                set: { settings.setNotificationHistoryEnabled($0) }
            ))
            Text("Off by default. When on, \(ProductName.display) keeps at most 200 notifications for 7 days on this Mac. Turning it off deletes the history.")
                .font(.caption).foregroundStyle(.secondary)
            if settings.notificationHistoryEnabled {
                HStack {
                    Button("Show History…") { showingHistory = true }
                    Button("Clear History", role: .destructive) { actions.clearNotificationHistory() }
                        .disabled(state.notificationHistory.isEmpty)
                }
            }
        }
        .sheet(isPresented: $showingHistory) { historySheet }
        Section("Clipboard") {
            Toggle(isOn: Binding(
                get: { settings.autoSendClipboard },
                set: { settings.setAutoSendClipboard($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Send what I copy to my phone")
                    Text("Copy on this Mac and paste on the phone, like Universal Clipboard. The last copy wins.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { settings.refuseSensitiveClipboard },
                set: { settings.setRefuseSensitiveClipboard($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Don't send passwords")
                    Text("Items a password manager marks as concealed stay on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            // ux 2026-12-28: information, not a choice: the protection is the floor; the phone decides what it sends.
            VStack(alignment: .leading, spacing: 1) {
                Text("Codes and passwords from your phone")
                Text("Hidden from clipboard history, not passed on to your iPhone or iPad, and cleared after 1 minute unless you've copied something else. Which ones your phone sends is set on the phone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        Section("Diagnostics") {
            Text("Exports a bounded event log without clipboard text, notification content, file names, or addresses; devices appear only as short identifier prefixes.")
                .font(.caption).foregroundStyle(.secondary)
            Text("The connection history is kept only on this Mac (about 1 MB) and is included in the export.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Export Diagnostics…") { actions.exportDiagnostics() }
            Button("Show Diagnostics Log Folder") { actions.revealDiagnostics() }
            #if DEBUG
            if state.bluetoothRunning {
                Button("Test BLE Link") { actions.testBleLinks() }
            }
            #endif
        }
        Section {} footer: {
            Text("\(ProductName.display) connects your devices directly, over your local network or Bluetooth. Nothing goes through a server.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var historySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Notification History").font(.headline)
            if state.notificationHistory.isEmpty {
                Text("No forwarded notifications yet.").foregroundStyle(.secondary)
            } else {
                List(Array(state.notificationHistory.prefix(200))) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.applicationName).font(.headline)
                            Spacer()
                            Text(item.receivedAt, format: .dateTime.day().month().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !item.title.isEmpty { Text(item.title).fontWeight(.medium) }
                        if !item.text.isEmpty { Text(item.text).lineLimit(3).foregroundStyle(.secondary) }
                    }
                    .textSelection(.enabled)
                }
            }
            HStack {
                Spacer()
                Button("Done") { showingHistory = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 460)
    }

    // MARK: Labs

    /// One row per paired phone: the switch asks the phone; the line under it says where the request stands.
    private func phoneAppsRow(_ phone: PairedDevice) -> some View {
        let granted = settings.phoneAppsPhones.contains(phone.id)
        let request = settings.phoneAppsRequests[phone.id]
        let waiting: Bool = { if case .waiting? = request { return true } else { return false } }()
        let caption: String = {
            if granted { return "On" }
            switch request {
            case .waiting?: return "Waiting for your OK on \(phone.name)… Open Telun on the phone if you see no notification."
            case .declined?: return "\(phone.name) said no. Turn on to ask again."
            case .permissionNeeded?: return "\(phone.name) needs access to contacts, call log and texts. Open Telun on the phone."
            case .unreachable?: return "\(phone.name) is not connected. Connect it and try again."
            case nil: return "Off"
            }
        }()
        return Toggle(isOn: Binding(
            get: { granted || waiting },
            set: { on in if on { actions.requestPhoneApps(phone.id) } else { actions.disablePhoneApps(phone.id) } }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text(phone.name)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var labs: some View {
        Section {
            Text("Early features. They may change or go away.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Phone & Messages") {
            Text("Your phone's Phone and Messages apps on this Mac: keypad, recent calls, contacts and texts (SMS and MMS). Calls start on your phone; tap Call there. Chats (RCS) are not shown. Turning it on here asks your phone: you allow it there, once, with one tap.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(state.pairedDevices.filter { !$0.isMacPin }) { phone in
                phoneAppsRow(phone)
            }
            if state.pairedDevices.allSatisfy({ $0.isMacPin }) {
                Text("Pair a phone first.").font(.caption).foregroundStyle(.secondary)
            }
            if settings.phoneAppsEnabled {
                Toggle(isOn: Binding(get: { settings.calendarTitlesEnabled }, set: { settings.setCalendarTitlesEnabled($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Show event titles from shared calendars")
                        Text("Next to a call, the name of the meeting the other person is in, when their calendar in Calendar shares event details. Otherwise just busy or free. Stays on this Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent {
                    Button(PhoneAppsLaunchers.installed ? "Update" : "Add to Applications") {
                        launcherStatus = PhoneAppsLaunchers.install() ?? "Added to Applications in your home folder. Drag them to the Dock to keep them there."
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Telun Phone and Telun Messages")
                        Text(launcherStatus ?? "Their own icons in Launchpad, Spotlight and the Dock. They open these windows in Telun.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section("Webcam") {
            Toggle(isOn: Binding(get: { settings.webcamEnabled }, set: { settings.setWebcamEnabled($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Webcam · Labs")
                    Text("A Webcam button in the notch shows your phone's camera here. Preparation for a coming feature; turn it on on the phone too (Labs).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("Default lens", selection: Binding(get: { settings.webcamLens }, set: { settings.setWebcamLens($0) })) {
                ForEach(["0.6×", "1×", "3×", "Front"], id: \.self) { Text($0).tag($0) }
            }
            .disabled(!settings.webcamEnabled)
            Picker("Quality", selection: Binding(get: { settings.webcamQuality }, set: { settings.setWebcamQuality($0) })) {
                Text("1080p (recommended)").tag("1080p")
                Text("720p").tag("720p")
            }
            .disabled(!settings.webcamEnabled)
        }
        Section("Quick Actions") {
            // PROD-57: which buttons the panel and the notch show (the same on every phone's card). Disconnect is not here.
            ForEach([("clipboard", "Clipboard", "Sends this Mac's clipboard to the phone."),
                     ("sendFiles", "Send Files", "Chooses files on this Mac and sends them to the phone."),
                     ("ping", "Ping", "Plays a short alert on the phone."),
                     ("ring", "Ring", "Rings the phone so you can find it."),
                     ("bluetoothOnly", "Bluetooth Only", "Switches the connection with the phone to Bluetooth only, and back.")], id: \.0) { name, title, detail in
                Toggle(isOn: Binding(get: { !settings.hiddenQuickActions.contains(name) },
                                     set: { settings.setQuickActionShown(name, $0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        Section {
            Toggle(isOn: Binding(
                get: { settings.notchIslandEnabled },
                set: { settings.setNotchIslandEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Notch island · Beta")
                    Text("On a Mac with a notch, \(ProductName.display) grows out of the notch: calls, transfers, clipboard, messages and quick actions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { settings.notchShowsMusic },
                set: { settings.setNotchShowsMusic($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Show music in notch")
                    Text("While your phone plays, the notch shows the artwork; click it for the player.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.notchIslandEnabled)
            Picker(selection: Binding(
                get: { settings.fileDropCorner },
                set: { settings.setFileDropCorner($0) }
            )) {
                ForEach(DropCorner.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drop corner · Beta")
                    Text("While you drag a file, a small black circle appears in this corner; drop the file on it to send it to your phone.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { settings.notchIslandOnAllDisplays },
                set: { settings.setNotchIslandOnAllDisplays($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Also on displays without a notch")
                    Text("A small drop at the top of the screen; click it to open the island.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.notchIslandEnabled)
        }
        if LabsBuild.enabled {   // REL-29: Remote Start is Labs only
            Section {
                Toggle(isOn: Binding(
                    get: { settings.globalFeatures[.remoteScreenShare] != false },
                    set: { settings.setGlobal(.remoteScreenShare, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Remote Start · Beta")
                        Text(TelunFeature.remoteScreenShare.settingsSubtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func makeDefaultPhoneLinkHandler() {
        let applicationURL = Bundle.main.bundleURL
        guard applicationURL.pathExtension == "app" else {
            phoneLinkStatus = "Could not register: run the installed \(ProductName.display) app."
            return
        }
        NSWorkspace.shared.setDefaultApplication(
            at: applicationURL,
            toOpenURLsWithScheme: "tel"
        ) { error in
            DispatchQueue.main.async {
                phoneLinkStatus = error.map { "Could not register \(ProductName.display): \($0.localizedDescription)" }
            }
        }
    }
}
