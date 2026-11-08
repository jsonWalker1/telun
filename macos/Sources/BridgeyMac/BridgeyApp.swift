import AppKit
import Foundation
import SwiftUI

@main
struct BridgeyApp: App {
    @NSApplicationDelegateAdaptor(PhoneURLHandler.self) private var phoneURLHandler
    @StateObject private var discovery: BonjourDiscovery
    @StateObject private var pairing: PairingCoordinator
    @StateObject private var settings: BridgeySettings
    /// MD-4: which device the user selected in the panel's device list. UI state only.
    @StateObject private var deviceSelection = DeviceSelection()
    private let settingsWindow: SettingsWindowController
    /// NSServices: "Call with Bridgey" and Finder's "Send to Bridgey…".
    private let services: BridgeyServices
    private let globalMediaCommandCenter: GlobalMediaCommandCenter

    init() {
        LegacyPreferences.migrateIfNeeded()
        let settings = BridgeySettings()
        _settings = StateObject(wrappedValue: settings)
        let local = LocalDevice.load(name: settings.deviceName)
        let discovery = BonjourDiscovery(local: local)
        _discovery = StateObject(wrappedValue: discovery)
        let pairing = PairingCoordinator(local: local, settings: settings)
        pairing.observe(discovery)
        _pairing = StateObject(wrappedValue: pairing)
        let callServiceProvider = CallServiceProvider { [weak pairing] number in pairing?.sendCallWhenConnected(number) }
        let settingsWindow = SettingsWindowController(discovery: discovery, pairing: pairing, settings: settings)
        self.settingsWindow = settingsWindow
        services = BridgeyServices(
            call: callServiceProvider,
            files: FileSendServiceProvider(pairing: pairing, onOpenSettings: settingsWindow.show)
        )
        NSApplication.shared.servicesProvider = services
        NSUpdateDynamicServices()

        globalMediaCommandCenter = GlobalMediaCommandCenter(mediaRemote: pairing.mediaRemote, mediaController: pairing.mediaController,
                                                            remoteRoutable: { [weak pairing] in pairing?.mediaRemoteRoutable() ?? false },
                                                            record: { [weak pairing] event, outcome in pairing?.recordMediaDiagnostic(event: event, outcome: outcome) })
        phoneURLHandler.configure { [weak pairing] number in pairing?.sendCallWhenConnected(number) }
    }

    var body: some Scene {
        MenuBarExtra("Bridgey", systemImage: menuBarSymbol) {
            BridgeyPanel(
                discovery: discovery,
                pairing: pairing,
                settings: settings,
                deviceSelection: deviceSelection,
                onOpenSettings: settingsWindow.show
            )
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbol: String {
        if pairing.fileTransferActive { return "arrow.up.arrow.down.circle.fill" }
        if case .connected = pairing.state { return "link.circle.fill" }
        return "link.circle"
    }
}

private struct BridgeyPanel: View {
    @ObservedObject var discovery: BonjourDiscovery
    @ObservedObject var pairing: PairingCoordinator
    @ObservedObject var settings: BridgeySettings
    @ObservedObject var deviceSelection: DeviceSelection
    let onOpenSettings: () -> Void
    @State private var showingDeviceDetails = false
    @State private var confirmingIdentityReset = false
    @State private var forgetAndPairTarget: DeviceListItem?
    /// MD-4c: telemetry is subscribed only while the panel is actually visible. A MenuBarExtra
    /// window's view can outlive its window, so onChange alone must not resubscribe a closed panel.
    @State private var panelVisible = false

    /// MD-4: every connected peer from the directory.
    private var deviceItems: [DeviceListItem] {
        // P5: a phone without a TCP session stays listed (marked Bluetooth-only) while its BLE link is
        // up or its held player waits, unreachable, for the grace.
        DeviceList.items(pairing.deviceDirectory, bluetoothLinked: pairing.devicesKeptWithoutSession,
                         blocked: pairing.blockedDeviceIDs, forgottenThere: pairing.forgottenThereDeviceIDs,
                         identityLostThere: pairing.peerIdentityLostDeviceIDs)
    }

    /// Connected devices, and devices that only need attention (never shown as connected).
    private var connectedItems: [DeviceListItem] { DeviceList.partition(deviceItems).connected }
    private var attentionItems: [DeviceListItem] { DeviceList.partition(deviceItems).attention }

    /// MD-4b: the selected peer, kept apart from the peer legacy features are routed through.
    private var context: SelectedDeviceContext {
        SelectedDeviceContext.make(
            items: connectedItems,
            selectedDeviceID: deviceSelection.selectedDeviceID,
            routedDeviceID: pairing.deviceDirectory.first(where: \.isRouted)?.deviceID
        )
    }

    var body: some View {
        MenuBarPanelSurface {
            panelContent
        }
        .onAppear {
            panelVisible = true
            pairing.refreshNotificationAuthorization()
            deviceSelection.reconcile(with: deviceItems)
            showSelectedTelemetry()
        }
        // MD-4c: telemetry is subscribed only while the panel is open, and only for the shown peer.
        .onDisappear {
            panelVisible = false
            pairing.showTelemetry(for: nil)
        }
        .onChange(of: isConnected) { connected in
            if !connected { showingDeviceDetails = false }
        }
        .onChange(of: pairing.deviceDirectoryRevision) { _ in
            deviceSelection.reconcile(with: deviceItems)
            showSelectedTelemetry()
        }
        .onChange(of: pairing.state) { _ in
            deviceSelection.reconcile(with: deviceItems)
            showSelectedTelemetry()
        }
        .onChange(of: pairing.devicesKeptWithoutSession) { _ in
            deviceSelection.reconcile(with: deviceItems)
            showSelectedTelemetry()
        }
        .onChange(of: deviceSelection.selectedDeviceID) { _ in
            showingDeviceDetails = false
            showSelectedTelemetry()
        }
    }

    /// The panel shows the selected peer's telemetry (nothing when no peer is selected).
    private func showSelectedTelemetry() {
        pairing.showTelemetry(for: panelVisible ? context.selected?.deviceID : nil)
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bridgey").font(.headline)
                    Text(headerSubtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Circle()
                    .fill(isConnected ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
            }

            if !settings.hasCompletedOnboarding {
                welcomeCard
            } else {
                if let reason = pairing.identityRecovery {
                    identityRecoveryCard(reason)
                }
                if !pairing.devicesToPairAgain.isEmpty {
                    pairAgainCard(pairing.devicesToPairAgain)
                }
                ForEach(pairing.stillPairedThere.sorted(by: { $0.key < $1.key }), id: \.key) { id, name in
                    stillPairedCard(deviceID: id, name: name)
                }
                if let name = pairing.forgotWithoutReaching {
                    statusCard(title: "Almost done",
                               detail: "On \(name), tap Pair next to this Mac. Both screens will show a code.",
                               progress: false)
                }
                switch pairing.state {
                case let .verification(name, code): verificationCard(name: name, code: code)
                case let .connecting(name): statusCard(title: "Connecting to \(name)", detail: "Establishing a secure session…", progress: true)
                case let .failed(message): failureCard(message)
                case .connected, .idle: EmptyView()
                }
                if !connectedItems.isEmpty { deviceShell }
                if !attentionItems.isEmpty { attentionSection }
                // Nearby never disappears: always while nothing is connected, else when it lists anyone.
                if connectedItems.isEmpty || !nearbyPeers.isEmpty { nearbyDevices }
                // MD-7: handoff cards from every peer, each naming its sender - also after the
                // sender disconnected (opening a link or a book needs no connection).
                QuickActionsPanel(actions: pairing.quickActions)
            }

            if !pairing.fileTransfers.isEmpty {
                Divider()
                FileTransfersSummaryButton(count: pairing.fileTransfers.count) {
                    pairing.showFileTransferWindow()
                }
            }

            Divider()
            HStack {
                Button(action: onOpenSettings) {
                    Label("Settings", systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .help("Settings")
                // QR Pairing v1 (§10.3): the entry for a new pairing.
                Button("Pair New Phone…") { pairing.showQrPairingWindow() }
                    .buttonStyle(.plain)
                    .disabled(pairing.identityRecovery != nil)
                Spacer()
                Button("Quit Bridgey") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(16)
    }

    /// Any peer connected (peer-centric: no single "connected device"); attention items are not.
    private var isConnected: Bool { !connectedItems.isEmpty }

    private var headerSubtitle: String {
        if pairing.identityRecovery != nil { return "Not connected · action needed on this Mac" }
        let connected = connectedItems
        switch connected.count {
        case 0:
            switch attentionItems.count {
            case 0: return "Ready on your local network"
            case 1: return "Not connected · 1 device needs attention"
            default: return "Not connected · \(attentionItems.count) devices need attention"
            }
        case 1:
            if pairing.mediaUnreachable == connected[0].deviceID && !pairing.bleLinkedDeviceIDs.contains(connected[0].deviceID) {
                return "Phone unreachable"
            }
            return connected[0].bluetoothOnly ? "Connected over Bluetooth" : "Connected securely"
        default:
            return "\(connected.count) devices connected"
        }
    }

    /// MD-4b device-centric shell: the peers, the selected peer's card, and where legacy
    /// single-peer features currently go. The selected peer never shows another peer's state.
    @ViewBuilder
    private var deviceShell: some View {
        if connectedItems.count > 1 && !showingDeviceDetails {
            DeviceListSection(items: connectedItems, selection: deviceSelection)
        }

        if let selected = context.selected {
            if showingDeviceDetails {
                deviceDetailsView(device: selected)
            } else {
                connectedCard(device: selected, legacy: context.legacyFeaturesApply)
            }
        } else {
            Text("Select a device to see it and act on it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if pairing.macRinging {
            Button { pairing.stopLocalRinging() } label: { Label("Silence this Mac", systemImage: "speaker.slash") }
                .buttonStyle(.plain).font(.caption).foregroundStyle(Color.accentColor)
        }
        if let routed = context.legacyFeaturesUseOtherPeer {
            legacyRoutingRow(routed: routed, selected: context.selected)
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
                    .buttonStyle(.plain).font(.caption).foregroundStyle(Color.accentColor)
                if pairing.fileTransferActive {
                    Text("Switching stops the file transfer in progress.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func statusLine(_ line: DeviceConnectionStatus.Line) -> some View {
        Text(line.text)
            .font(.caption2)
            .foregroundStyle(line.tone == .warning ? Color.orange : Color.secondary)
            .lineLimit(2)
    }

    @ViewBuilder
    /// The selected peer's card. Its identity comes from the directory; `legacy` sections (state of
    /// features that still use the routed peer) appear only when this peer IS the routed peer.
    private func connectedCard(device: DeviceListItem, legacy: Bool) -> some View {
        // MD-4c: telemetry is this peer's own (per-device), shown whether or not it is routed.
        let deviceTelemetry = pairing.telemetry[device.deviceID]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.gradient)
                    Image(systemName: device.systemImage)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline).lineLimit(1)
                    if !device.detail.isEmpty {
                        Text(device.detail).font(.caption2).foregroundStyle(.secondary)
                    }
                    // P5: TCP and Bluetooth, each on its own line (only while BLE is on; without it the
                    // card exists only with a TCP session). From PeerReachability, refreshed every 5 s.
                    if pairing.bleTransportRunning {
                        TimelineView(.periodic(from: .now, by: 5)) { _ in
                            let status = pairing.connectionStatus(for: device.deviceID)
                            VStack(alignment: .leading, spacing: 1) {
                                statusLine(status.tcp)
                                if let ble = status.ble { statusLine(ble) }
                            }
                        }
                    }
                    if pairing.isTelemetryAvailable(.battery, for: device.deviceID) {
                        if let battery = deviceTelemetry?.battery {
                            Label(
                                "\(battery.level)%\(battery.isCharging ? " · Charging" : "")",
                                systemImage: battery.isCharging ? "battery.100percent.bolt" : batterySymbol(battery.level)
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Text("Waiting for battery status…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if pairing.isTelemetryAvailable(.storage, for: device.deviceID) {
                        if let storage = deviceTelemetry?.storage {
                            let freeBytes = max(storage.totalBytes - storage.usedBytes, 0)
                            Label(
                                "\(formattedByteCount(freeBytes)) free",
                                systemImage: "internaldrive"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Text("Waiting for storage status…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if pairing.isTelemetryAvailable(.memory, for: device.deviceID), let memory = deviceTelemetry?.memory {
                        let freeBytes = max(memory.totalBytes - memory.usedBytes, 0)
                        Text("🧠 \(formattedByteCount(freeBytes)) free")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if pairing.isTelemetryAvailable(.cpu, for: device.deviceID), case .available(let percent) = deviceTelemetry?.cpu {
                        Text("⚙ \(percent)% CPU")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if pairing.isTelemetryAvailable(.temperature, for: device.deviceID), case .known(let thermalState, let celsius) = deviceTelemetry?.temperature {
                        let (label, _) = thermalDisplayLabel(thermalState)
                        Text(celsius.map { "🌡 \($0)°C" } ?? "🌡 \(label)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { showingDeviceDetails = true } label: {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("\(device.name) details")
                if !device.bluetoothOnly { // no TCP session to disconnect
                    Button { pairing.disconnect(deviceID: device.deviceID) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(legacy && pairing.fileTransferActive)
                        .help("Disconnect \(device.name)")
                }
            }

            if legacy, let call = pairing.remoteCall {
                VStack(alignment: .leading, spacing: 8) {
                    Label(remoteCallStatusTitle(call.type), systemImage: "phone.arrow.down.left.fill")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                    Text(call.caller.isEmpty ? call.applicationName : call.caller)
                        .font(.title3).fontWeight(.semibold).lineLimit(2)
                    if !call.detail.isEmpty && call.detail != call.caller {
                        Text(call.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !call.actions.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(call.actions.prefix(3))) { action in
                                Button(action.title) { pairing.performRemoteCallAction(action) }
                                    .buttonStyle(.bordered)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    } else {
                        Text("Use the phone to control this call.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // MD-10: the player belongs to the phone it came from, not to the routed peer.
            if pairing.mediaRemote.deviceID == device.deviceID {
                MediaRemoteCard(media: pairing.mediaRemote)
                // P5: whether the shown state is live on the path in use, or only the last known one.
                if pairing.bleTransportRunning { TimelineView(.periodic(from: .now, by: 5)) { _ in
                    if let media = pairing.connectionStatus(for: device.deviceID).media {
                        statusLine(media)
                    }
                } }
            }

            LazyVGrid(columns: quickActionColumns, spacing: 8) {
                // MD-5: the clipboard goes to this peer, whichever peer legacy features use.
                if isEligible(device, for: .clipboard) {
                    actionButton("Clipboard", icon: "doc.on.clipboard") { pairing.sendClipboard(to: device.deviceID) }
                        .help("Send the clipboard to \(device.name)")
                }
                // MD-6: files go to this peer, whichever peer legacy features use.
                if isEligible(device, for: .files) {
                    actionButton("Send Files…", icon: "paperplane") { pairing.chooseAndSendFiles(to: device.deviceID) }
                        .help("Choose files to send to \(device.name)")
                }
                // MD-3/4b: Ping and Find act on this peer itself.
                if pairing.find.isRinging(device.deviceID) {
                    actionButton("Stop", icon: "stop.circle") { pairing.stopFinding(device.deviceID) }
                } else if isEligible(device, for: .findDevice) {
                    actionButton("Ring", icon: "bell") { pairing.startFinding(device.deviceID) }
                        .help("Ring \(device.name)")
                }
                if isEligible(device, for: .ping) {
                    actionButton("Ping", icon: "wave.3.right") { pairing.sendPing(to: device.deviceID) }
                        .help("Play a short alert on \(device.name)")
                }
                if legacy && pairing.isFeatureAvailable(.calls) {
                    actionButton("Call", icon: "phone.arrow.up.right") { pairing.sendCallFromClipboard() }
                        .help("Call the phone number currently in the clipboard")
                }
                // MD-7: the copied link goes to this peer, whichever peer legacy features use.
                if isEligible(device, for: .linkToPhone) {
                    actionButton("Link", icon: "link") { pairing.quickActions.sendClipboardLink(to: device.deviceID) }
                        .help("Send the copied link to \(device.name)")
                }
                // M2: no BridgeyFeature gate yet (that lands in M3, matching the video channel
                // itself) - the window shows "waiting for stream" until Android actually starts one.
                if legacy {
                    actionButton("Screen", icon: "rectangle.on.rectangle") { pairing.showScreenShareWindow() }
                }
            }
            if legacy &&
                !isEligible(device, for: .clipboard) &&
                !isEligible(device, for: .files) &&
                !isEligible(device, for: .findDevice) &&
                !isEligible(device, for: .ping) &&
                !isEligible(device, for: .linkToPhone) &&
                !pairing.isFeatureAvailable(.calls) {
                Text("Quick actions are turned off in Settings on one of your devices.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let status = pairing.clipboardStatus {
                Label(status, systemImage: status.hasPrefix("Delivered") ? "checkmark.circle.fill" : "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if legacy, let status = pairing.callStatus {
                Label(status, systemImage: status == "Call started on Android" ? "phone.fill" : "phone.badge.clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let status = pairing.pingStatus {
                Label(status, systemImage: status.hasPrefix("Ping delivered") ? "checkmark.circle.fill" : "wave.3.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if pairing.isFeatureAvailable(.notifications) && !pairing.notificationsAuthorized {
                Button { pairing.enableNotifications() } label: {
                    Label(
                        pairing.notificationPermissionDetermined ? "Open notification settings" : "Enable Mac notifications",
                        systemImage: "bell.badge"
                    )
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L10n.text("welcome.title", fallback: "Welcome to Bridgey"), systemImage: "link.circle.fill")
                .font(.headline)
            Text(L10n.text(
                "welcome.body",
                fallback: "Keep your Mac and phone on the same local network. Choose a device, compare the pairing code, and confirm it on both devices. Optional permissions are requested only when you use the related feature."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            Button(L10n.text("welcome.continue", fallback: "Get started")) {
                settings.completeOnboarding()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Closes the welcome guide and starts device discovery")
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Whether the feature is offered from this Mac to that peer (MD-2 applicability).
    private func isEligible(_ device: DeviceListItem, for feature: FeatureApplicability.Feature) -> Bool {
        pairing.targets(for: feature).contains { $0.deviceID == device.deviceID }
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel(title)
        .accessibilityHint("Runs the \(title.lowercased()) action for the connected device")
    }

    /// MD-4c: details of the selected peer's own telemetry.
    @ViewBuilder
    private func deviceDetailsView(device: DeviceListItem) -> some View {
        let deviceTelemetry = pairing.telemetry[device.deviceID]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button { showingDeviceDetails = false } label: {
                    Image(systemName: "chevron.left").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Text(device.name).font(.headline).lineLimit(1)
                Spacer()
            }

            if pairing.isTelemetryAvailable(.storage, for: device.deviceID) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Storage").font(.subheadline.weight(.semibold))
                    if let storage = deviceTelemetry?.storage {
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

            if pairing.isTelemetryAvailable(.memory, for: device.deviceID) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Memory").font(.subheadline.weight(.semibold))
                    if let memory = deviceTelemetry?.memory {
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

            if pairing.isTelemetryAvailable(.cpu, for: device.deviceID) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CPU").font(.subheadline.weight(.semibold))
                    switch deviceTelemetry?.cpu {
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

            if pairing.isTelemetryAvailable(.temperature, for: device.deviceID) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Temperature").font(.subheadline.weight(.semibold))
                    switch deviceTelemetry?.temperature {
                    case .known(let thermalState, let celsius):
                        let (label, _) = thermalDisplayLabel(thermalState)
                        Text(celsius.map { "🌡 \($0)°C" } ?? "🌡 \(label)").font(.caption)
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
    }

    private func formattedByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    /// Discovered devices that are neither connected nor listed under Needs attention.
    private var nearbyPeers: [DiscoveredPeer] {
        let shown = Set(deviceItems.map(\.deviceID))
        return discovery.peers.filter { peer in peer.deviceIDHint.map { !shown.contains($0) } ?? true }
    }

    private var nearbyDevices: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Nearby devices").font(.subheadline.weight(.semibold))
            if nearbyPeers.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Looking for Android devices")
                        Text("Keep both devices on the same Wi‑Fi network.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
            } else {
                ForEach(nearbyPeers) { peer in
                    Button {
                        if let host = peer.host, let port = peer.port {
                            pairing.pair(host: host, port: port, peerName: peer.deviceNameHint, deviceID: peer.deviceIDHint)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "smartphone").frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(peer.deviceNameHint).lineLimit(1)
                                Text(peer.deviceIDHint.map(pairing.trustedDeviceIDs.contains) == true ? "Paired · click to reconnect" : "Click to pair")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                    // Without its own key this Mac cannot pair or reconnect (the recovery card explains).
                    .disabled(pairing.identityRecovery != nil)
                    .help(pairing.identityRecovery != nil ? "Reset this Mac's identity first." : "")
                }
            }
        }
    }

    /// Devices that are not connected and need the user (never shown as connected, never hidden).
    private var attentionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Needs attention").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(attentionItems) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: item.systemImage).frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).lineLimit(1)
                            Label(item.statusText, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Text(item.blocked
                         ? "Bridgey stopped a connection from a device using this name because it couldn't confirm it's the \(item.name) you paired. Nothing was shared and your settings are unchanged."
                         : item.forgottenThere ? "\(item.name) no longer recognises this Mac, so they can't connect. Pair them again to keep using Bridgey."
                         : "Open Bridgey on \(item.name) and follow the steps there. Nothing to do on this Mac yet.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // A blocked device is never offered Forget here: anyone on the network can cause that mark.
                    // QR R2: a hint may show the local Re-pair entry of a pinned phone, never open it itself.
                    if pairing.canRepair(item.deviceID) {
                        Button("Re-pair \(item.name)…") { pairing.showQrPairingWindow(repair: item.deviceID) }
                            .buttonStyle(.borderedProminent)
                    } else if !item.blocked && item.forgottenThere {
                        Button("Pair Again…") { forgetAndPairTarget = item }.buttonStyle(.borderedProminent)
                    }
                }
                .accessibilityElement(children: .contain)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .alert("Pair “\(forgetAndPairTarget?.name ?? "")” again?",
               isPresented: Binding(get: { forgetAndPairTarget != nil }, set: { if !$0 { forgetAndPairTarget = nil } }),
               presenting: forgetAndPairTarget) { item in
            Button("Pair Again", role: .destructive) { pairing.forgetAndPairAgain(deviceID: item.deviceID) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("This Mac forgets \(item.name) and pairs with it again. Continue only if Bridgey on \(item.name) is asking you to pair this Mac.")
        }
    }

    /// The device still has an old pairing with this Mac: nothing happens here until it is forgotten there.
    private func stillPairedCard(deviceID: String, name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Waiting for \(name)").fontWeight(.medium)
            Text("On \(name), tap Pair again. Both screens will then show a code.")
                .font(.caption).foregroundStyle(.secondary)
            if let peer = discovery.peers.first(where: { $0.deviceIDHint == deviceID }), let host = peer.host, let port = peer.port {
                Button("Try Again") { pairing.pair(host: host, port: port, peerName: name, deviceID: deviceID) }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    /// After Reset Identity: which devices to pair again (names only, kept in memory).
    private func pairAgainCard(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pair your devices again").fontWeight(.medium)
            Text("Open Bridgey on \(names.joined(separator: ", ")). Each one will ask to pair this Mac again.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Done") { pairing.dismissDevicesToPairAgain() }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    private func statusCard(title: String, detail: String, progress: Bool) -> some View {
        HStack(spacing: 12) {
            if progress { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    /// Shown only while this Mac's own key is lost or unusable (never because of a peer).
    private func identityRecoveryCard(_ reason: MacIdentity.Status) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Pair your devices again", systemImage: "exclamationmark.triangle.fill")
                .fontWeight(.medium).foregroundStyle(.orange)
                .accessibilityAddTraits(.isHeader)
            Text("Bridgey on this Mac can no longer recognise your devices. To keep them safe, each one needs to be paired again with a code.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Start Over…") { confirmingIdentityReset = true }.buttonStyle(.borderedProminent)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .alert("Forget all devices on this Mac?", isPresented: $confirmingIdentityReset) {
            Button("Forget All Devices", role: .destructive) { pairing.resetIdentity() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They can't connect to this Mac now anyway. Next, you pair each one again with a code.")
        }
    }

    /// "482913" → "482 913": easier to compare across two screens.
    private func groupedCode(_ code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }

    private func verificationCard(name: String, code: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Check the Code").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Make sure \(name) shows the same code:").font(.caption)
            Text(groupedCode(code)).font(.system(size: 32, weight: .semibold, design: .monospaced))
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
            Text("This makes sure you're pairing with your own device.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Codes Match") { pairing.confirm() }.buttonStyle(.borderedProminent)
                Button("They're Different") { pairing.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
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
                Button("Dismiss") { pairing.cancel() }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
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
        [GridItem(.flexible(), spacing: 8), GridItem(.flexible())]
    }
}

@MainActor
private final class SettingsWindowController {
    private let discovery: BonjourDiscovery
    private let pairing: PairingCoordinator
    private let settings: BridgeySettings
    private var window: NSWindow?

    init(discovery: BonjourDiscovery, pairing: PairingCoordinator, settings: BridgeySettings) {
        self.discovery = discovery
        self.pairing = pairing
        self.settings = settings
    }

    func show() {
        if window == nil {
            let content = SettingsView(discovery: discovery, pairing: pairing, settings: settings)
            let created = NSWindow(contentViewController: NSHostingController(rootView: content))
            created.title = "Bridgey Settings"
            created.styleMask = [.titled, .closable, .miniaturizable]
            created.setContentSize(NSSize(width: 600, height: 680))
            created.isReleasedWhenClosed = false
            created.setFrameAutosaveName("BridgeySettingsWindow")
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @ObservedObject var discovery: BonjourDiscovery
    @ObservedObject var pairing: PairingCoordinator
    @ObservedObject var settings: BridgeySettings
    @State private var editedName = ""
    @State private var forgetTarget: TrustedDeviceInfo?
    @State private var forgetAndPairTarget: TrustedDeviceInfo?
    @State private var phoneLinkStatus: String?

    private func pairedDeviceRow(_ device: TrustedDeviceInfo) -> some View {
        DisclosureGroup(device.name) {
            Text("Choose what this Mac may use with this device.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(BridgeyFeature.allCases) { feature in featureToggle(feature, device: device) }
            // QR Pairing v1 R4a / E5: Re-pair only for a phone this Mac authenticated over QR.
            if pairing.canRepair(device.id) {
                Button("Re-pair \(device.name)…") { pairing.showQrPairingWindow(repair: device.id) }
            } else {
                Text(pairing.isMacPin(device.id)
                     ? "\(device.name) can't be re-paired in this version."
                     : "To pair \(device.name) again, forget it here, then pair it as a new phone.")
                    .font(.caption).foregroundStyle(.secondary)
                if pairing.forgottenThereDeviceIDs.contains(device.id) && !pairing.blockedDeviceIDs.contains(device.id) {
                    Button("Pair Again…") { forgetAndPairTarget = device }
                }
            }
            Button("Forget…", role: .destructive) { forgetTarget = device }
        }
    }

    private func featureToggle(_ feature: BridgeyFeature, device: TrustedDeviceInfo) -> some View {
        let binding = Binding<Bool>(
            get: { settings.globalFeatures[feature] != false && settings.deviceFeatures[device.id]?[feature] != false },
            set: {
                settings.setForDevice(device.id, feature: feature, enabled: $0)
                if feature == .findDevice && !$0 { pairing.stopFinding(device.id) }
            }
        )
        let offRemotely = connectedDeviceID == device.id && pairing.remoteFeatures[feature] == false
        return Toggle(isOn: binding) {
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title)
                if offRemotely { Text("Off on \(device.name)").font(.caption2).foregroundStyle(.orange) }
            }
        }
        .disabled(settings.globalFeatures[feature] == false)
    }

    /// Paired devices: each with its features, and Forget behind a confirmation (Forget and Pair Again
    /// for a device that says it no longer has this pairing).
    private var pairedDevicesSection: some View {
        Section("Paired devices") {
            if pairing.trustedDevices.isEmpty { Text("No paired devices").foregroundStyle(.secondary) }
            Button("Pair New Phone…") { pairing.showQrPairingWindow() }
                .disabled(pairing.identityRecovery != nil)
            ForEach(pairing.trustedDevices) { device in pairedDeviceRow(device) }
        }
        .alert("Forget “\(forgetTarget?.name ?? "")”?",
               isPresented: Binding(get: { forgetTarget != nil }, set: { if !$0 { forgetTarget = nil } }),
               presenting: forgetTarget) { device in
            Button("Forget", role: .destructive) { pairing.forget(deviceID: device.id) }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            Text("This Mac stops connecting to \(device.name) and removes its settings. To use it again, pair both devices again. \(device.name) keeps listing this Mac until you forget it there too.")
        }
        .alert("Pair “\(forgetAndPairTarget?.name ?? "")” again?",
               isPresented: Binding(get: { forgetAndPairTarget != nil }, set: { if !$0 { forgetAndPairTarget = nil } }),
               presenting: forgetAndPairTarget) { device in
            Button("Pair Again", role: .destructive) { pairing.forgetAndPairAgain(deviceID: device.id) }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            Text("This Mac forgets \(device.name) and pairs with it again. Continue only if Bridgey on \(device.name) is asking you to pair this Mac.")
        }
    }

    var body: some View {
        Form {
            Section("Bridgey") {
                HStack {
                    TextField("Device name", text: $editedName)
                    Button("Save") {
                        settings.setDeviceName(editedName)
                        pairing.updateDeviceName(settings.deviceName)
                        discovery.updateDeviceName(settings.deviceName)
                    }
                    .disabled(editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editedName == settings.deviceName)
                }
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
                Toggle("Launch at login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
                if let message = settings.loginItemMessage { Text(message).font(.caption).foregroundStyle(.red) }
                HStack {
                    LabeledContent("Received files", value: settings.receiveFolderPath)
                    Button("Choose…") { settings.chooseReceiveFolder() }
                }
                Toggle("Allow file transfers with other Macs", isOn: Binding(
                    get: { settings.macToMacFilesEnabled },
                    set: { settings.setMacToMacFilesEnabled($0) }
                ))
                Text("Off by default. When off, this Mac neither offers files to nor accepts files from other Macs. Android devices are not affected.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    LabeledContent("Synced photos & videos", value: settings.syncFolderPath)
                    Button("Choose…") { settings.chooseSyncFolder() }
                }
                Picker("Save synced photos to", selection: Binding(
                    get: { settings.syncDestination },
                    set: { settings.setSyncDestination($0) }
                )) {
                    ForEach(PhotoSyncDestination.allCases) { destination in
                        Text(destination.title).tag(destination)
                    }
                }
            }
            Section("Features") {
                Text("These switches control what this Mac shares with every paired device. Changes appear on a connected device immediately.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(BridgeyFeature.allCases) { feature in
                    Toggle(feature.title, isOn: Binding(
                        get: { settings.globalFeatures[feature] != false },
                        set: {
                            settings.setGlobal(feature, enabled: $0)
                            if feature == .findDevice && !$0 { pairing.stopFinding() }
                        }
                    ))
                }
                if settings.globalFeatures[.notifications] != false && !pairing.notificationsAuthorized {
                    Button(pairing.notificationPermissionDetermined ? "Open notification settings" : "Enable Mac notifications") {
                        pairing.enableNotifications()
                    }
                }
            }
            Section("Phone links") {
                Text("Make Bridgey handle tel: links from browsers and other Mac applications. The browser still asks before opening Bridgey.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Use Bridgey for phone links") { makeDefaultPhoneLinkHandler() }
                if let phoneLinkStatus {
                    Text(phoneLinkStatus)
                        .font(.caption)
                        .foregroundStyle(phoneLinkStatus.hasPrefix("Could not") ? .red : .secondary)
                }
            }
            MediaSettingsView(media: pairing.mediaController)
            ShortcutSettingsView(shortcuts: pairing.shortcuts)
            Section("Notification history") {
                Toggle("Keep a private local history", isOn: Binding(
                    get: { settings.notificationHistoryEnabled },
                    set: { settings.setNotificationHistoryEnabled($0) }
                ))
                Text("Off by default. When enabled, Bridgey keeps at most 200 notifications for 7 days on this Mac. Turning it off deletes the history.")
                    .font(.caption).foregroundStyle(.secondary)
                if settings.notificationHistoryEnabled {
                    if pairing.notificationHistory.isEmpty {
                        Text("No forwarded notifications yet.").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(pairing.notificationHistory.prefix(20))) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.applicationName).font(.headline)
                                    Spacer()
                                    Text(item.receivedAt, format: .dateTime.day().month().hour().minute())
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if !item.title.isEmpty { Text(item.title).fontWeight(.medium) }
                                if !item.text.isEmpty {
                                    Text(item.text).lineLimit(3).foregroundStyle(.secondary)
                                }
                            }
                            .textSelection(.enabled)
                        }
                        Button("Clear history", role: .destructive) { pairing.clearNotificationHistory() }
                    }
                }
            }
            NotificationActionSettingsView(actions: pairing.notificationActions)
            pairedDevicesSection
            Section("Diagnostics") {
                Text("Exports a bounded event log without clipboard text, notification content, file names, or addresses; devices appear only as short identifier prefixes.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("The connection history is kept only on this Mac (about 1 MB) and is included in the export.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Export Diagnostics…") { pairing.exportDiagnostics() }
                Button("Show Diagnostics Log Folder") { pairing.revealDiagnosticsFolder() }
                if pairing.bleTransportRunning {
                    Button("Test BLE Link") { pairing.testBleLinks() }
                }
            }
            Text("Bridgey communicates directly over your local network. Clipboard, files, and notification content are encrypted in transit.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding(10)
        .frame(width: 560, height: 620)
        .onAppear {
            editedName = settings.deviceName
            pairing.refreshNotificationAuthorization()
            settings.refreshLoginItemStatus()
        }
    }

    private var connectedDeviceID: String? {
        if case let .connected(deviceID, _) = pairing.state { return deviceID }
        return nil
    }

    private func makeDefaultPhoneLinkHandler() {
        let applicationURL = Bundle.main.bundleURL
        guard applicationURL.pathExtension == "app" else {
            phoneLinkStatus = "Could not register: run the installed Bridgey.app bundle."
            return
        }
        NSWorkspace.shared.setDefaultApplication(
            at: applicationURL,
            toOpenURLsWithScheme: "tel"
        ) { error in
            DispatchQueue.main.async {
                phoneLinkStatus = error.map { "Could not register Bridgey: \($0.localizedDescription)" }
                    ?? "Bridgey will now open phone links."
            }
        }
    }
}
