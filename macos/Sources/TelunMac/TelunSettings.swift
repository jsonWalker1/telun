import AppKit
import Foundation
import ServiceManagement

enum TelunFeature: String, CaseIterable, Identifiable {
    case clipboard
    case files
    case notifications
    case battery
    case findDevice = "find_device"
    case ping
    case links
    case media
    case calls
    case photoSync = "photo_sync"
    case remoteScreenShare = "remote_screen_share"
    case storage
    case memory
    case cpu
    case temperature

    var id: String { rawValue }
    /// One line under the switch in Settings: what the feature does, in plain words.
    var settingsSubtitle: String {
        switch self {
        case .clipboard: "Send and receive copied text."
        case .files: "Send and receive files."
        case .notifications: "Show your phone's notifications on this Mac."
        case .battery: "Show a device's battery level."
        case .findDevice: "Ring a lost device, and let it ring this Mac."
        case .ping: "Play a short alert on a device."
        case .links: "Open a link from one device on the other."
        case .media: "Control your phone's music from this Mac."
        case .calls: "See calls on this Mac, answer them and place them."
        case .photoSync: "Copy new photos and videos from your phone to this Mac."
        case .remoteScreenShare: "Let a trusted Mac start showing your phone's screen."
        case .storage: "Show how much storage a device has free."
        case .memory: "Show how much memory a device uses."
        case .cpu: "Show how busy a device's processor is."
        case .temperature: "Show whether a device is running hot."
        }
    }

    var title: String {
        switch self {
        case .clipboard: "Clipboard"
        case .files: "File transfer"
        case .notifications: "Android notifications"
        case .battery: "Battery status"
        case .findDevice: "Find Device"
        case .ping: "Ping"
        case .links: "Web links"
        case .media: "Media controls"
        case .calls: "Calls from Mac"
        case .photoSync: "Photo & video sync"
        case .remoteScreenShare: "Remote Start from Trusted Mac"
        case .storage: "Storage information"
        case .memory: "Memory (RAM) information"
        case .cpu: "CPU usage"
        case .temperature: "Temperature / thermal status"
        }
    }

    /// Opt-in rather than Telun's usual default-on convenience features - lets a peer trigger
    /// local device behavior, so it must not be silently enabled until the user turns it on.
    static let optIn: Set<TelunFeature> = [.remoteScreenShare]
}

func featureEnabledByLegacyPeer(_ feature: TelunFeature) -> Bool {
    ![.calls, .ping, .links, .media, .photoSync, .remoteScreenShare, .storage, .memory, .cpu, .temperature].contains(feature)
}

enum PhotoSyncDestination: String, CaseIterable, Identifiable {
    case folderAndPhotos = "folder_and_photos"
    case photosOnly = "photos_only"
    case folderOnly = "folder_only"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .folderAndPhotos: "Folder and Photos"
        case .photosOnly: "Photos only"
        case .folderOnly: "Folder only"
        }
    }

    var savesToFolder: Bool { self != .photosOnly }
    var savesToPhotosLibrary: Bool { self != .folderOnly }
}

func effectiveFeatureEnabled(globalEnabled: Bool, deviceEnabled: Bool?) -> Bool {
    globalEnabled && deviceEnabled != false
}

func effectiveFeatureAvailable(localEnabled: Bool, remoteEnabled: Bool) -> Bool {
    localEnabled && remoteEnabled
}

final class ReceiveDirectoryAccess {
    let url: URL
    private let scoped: Bool

    init(url: URL, scoped: Bool) {
        self.url = url
        self.scoped = scoped
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

@MainActor
final class TelunSettings: ObservableObject {
    @Published private(set) var deviceName: String
    @Published private(set) var globalFeatures: [TelunFeature: Bool]
    @Published private(set) var deviceFeatures: [String: [TelunFeature: Bool]]
    @Published private(set) var receiveFolderPath: String
    @Published private(set) var syncFolderPath: String
    @Published private(set) var syncDestination: PhotoSyncDestination
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginItemMessage: String?
    @Published private(set) var hasCompletedOnboarding: Bool
    @Published private(set) var notificationHistoryEnabled: Bool
    /// Multi-device routing preference (no UI yet). Routing only: never identity or trust.
    @Published private(set) var deviceRoutingMode: DeviceRoutingMode
    /// The device today's single-peer features prefer when it is connected. Kept while offline.
    @Published private(set) var preferredDeviceID: String?
    /// MD-6: file transfers with other Macs. Off by default; Android <-> Mac is unaffected.
    @Published private(set) var macToMacFilesEnabled: Bool
    /// Reskin N0: the notch island on a screen with a notch. On by default (an explicit "off" is kept).
    @Published private(set) var notchIslandEnabled: Bool
    /// PROD-57: the quick actions hidden from the panel and the notch (DeviceCommand names); Bluetooth Only until added.
    @Published private(set) var hiddenQuickActions: Set<String>
    /// The island also on displays without a notch, as a small drop at the top centre. On by default
    /// (only matters while the island is on).
    @Published private(set) var notchIslandOnAllDisplays: Bool
    /// N5: the phone's music in the notch (artwork + equaliser); the wings cover menu items, so a switch.
    @Published private(set) var notchShowsMusic: Bool
    /// Files that arrive together show as one stack in the notch (ux 2026-11-22). On by default.
    @Published private(set) var groupReceivedFiles: Bool
    /// Webcam (ux 2026-11-22): the lens and quality the Mac asks the phone for.
    @Published private(set) var webcamLens: String
    /// Labs (2026-11-23): the Webcam button in the notch and panel. Off.
    @Published private(set) var webcamEnabled: Bool
    /// Labs: the phones that said yes to Phone & Messages on this Mac (their user allowed it on the phone).
    /// There is no global switch: it is on exactly while a phone is in this set.
    @Published private(set) var phoneAppsPhones: Set<String>
    /// A request this Mac sent that the phone has not granted: waiting, declined, ... (not stored).
    @Published private(set) var phoneAppsRequests: [String: PhoneAppsRequestStatus] = [:]
    var phoneAppsEnabled: Bool { !phoneAppsPhones.isEmpty }
    /// Labs, Phone & Messages (PROD-13): the title of the meeting the person you call is in, when their
    /// shared calendar gives it. Off.
    @Published private(set) var calendarTitlesEnabled: Bool
    /// The Screen button (the phone's screen in a window on this Mac) and that window. On; a choice of this Mac only.
    @Published private(set) var screenShareEnabled: Bool
    @Published private(set) var webcamQuality: String
    /// The notch suggests the file you're working on, to send in one click (ux 2026-11-22). On.
    @Published private(set) var suggestWorkingFile: Bool
    /// Received photos and videos are also added to Photos (add-only; files stay in Downloads). Off.
    @Published private(set) var addReceivedToPhotos: Bool
    /// Labs: the corner a file can be dropped into to send it ("off", "bottomLeft", "bottomRight").
    @Published private(set) var fileDropCorner: String
    /// Passwords (concealed clipboard items) are never sent; on by default, can be turned off.
    @Published private(set) var refuseSensitiveClipboard: Bool
    /// What the user copies on this Mac goes to the connected phone by itself (like Universal Clipboard); on by default.
    @Published private(set) var autoSendClipboard: Bool
    /// BLE transport: the authenticated BLE link behind the BLE control plane. Off until the user turns it on (setup
    /// guide, Settings); a change starts or stops it at once.
    @Published private(set) var bleTransportEnabled: Bool
    /// The setup guide's current step (raw value of `MacSetupStep`), so it resumes where the user left it.
    @Published private(set) var setupStep: String
    /// The user said this is not their first Mac: the setup guide takes the short path (the phone is already set up).
    @Published private(set) var setupSecondMac: Bool

    nonisolated static let bleTransportKey = "settings.transport.ble.enabled"

    nonisolated static func bleTransportEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: bleTransportKey) as? Bool ?? false
    }

    /// On unless the user turned it off: a missing key (a fresh install) means on.
    nonisolated static func notchIslandEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "settings.notch.enabled") as? Bool ?? true
    }

    private let defaults = UserDefaults.standard

    init() {
        let storedDefaults = UserDefaults.standard
        let systemName = Host.current().localizedName ?? "Mac"
        deviceName = storedDefaults.string(forKey: "settings.deviceName") ?? systemName
        hasCompletedOnboarding = storedDefaults.bool(forKey: "settings.onboarding.completed")
        notificationHistoryEnabled = storedDefaults.bool(forKey: "settings.notificationHistory.enabled")
        deviceRoutingMode = storedDefaults.string(forKey: "settings.routing.mode")
            .flatMap(DeviceRoutingMode.init(rawValue:)) ?? .singleActive
        preferredDeviceID = storedDefaults.string(forKey: "settings.routing.preferredDeviceID")
        macToMacFilesEnabled = storedDefaults.bool(forKey: "settings.files.macToMac.enabled")
        notchIslandEnabled = Self.notchIslandEnabled(in: storedDefaults)
        hiddenQuickActions = Set(storedDefaults.stringArray(forKey: "settings.quickActions.hidden") ?? ["bluetoothOnly"])
        notchIslandOnAllDisplays = storedDefaults.object(forKey: "settings.notch.allDisplays") as? Bool ?? true
        notchShowsMusic = storedDefaults.object(forKey: "settings.notch.music") as? Bool ?? true
        groupReceivedFiles = storedDefaults.object(forKey: "settings.files.groupReceived") as? Bool ?? true
        webcamLens = storedDefaults.string(forKey: "settings.webcam.lens") ?? "1×"
        webcamEnabled = storedDefaults.bool(forKey: "settings.labs.webcam")
        phoneAppsPhones = Set(storedDefaults.stringArray(forKey: "settings.labs.phoneApps.phones") ?? [])
        calendarTitlesEnabled = storedDefaults.bool(forKey: "settings.labs.calendarTitles")
        screenShareEnabled = LabsBuild.enabled && (storedDefaults.object(forKey: "settings.screenShare.enabled") as? Bool ?? true)   // REL-29
        webcamQuality = storedDefaults.string(forKey: "settings.webcam.quality") ?? "1080p"
        suggestWorkingFile = storedDefaults.object(forKey: "settings.files.suggestWorking") as? Bool ?? true
        addReceivedToPhotos = storedDefaults.bool(forKey: "settings.files.addToPhotos")
        fileDropCorner = storedDefaults.string(forKey: "settings.drop.corner") ?? "bottomRight"
        refuseSensitiveClipboard = storedDefaults.object(forKey: "settings.clipboard.refuseSensitive") as? Bool ?? true
        autoSendClipboard = storedDefaults.object(forKey: "settings.clipboard.autoSend") as? Bool ?? true
        bleTransportEnabled = Self.bleTransportEnabled(in: storedDefaults)
        setupStep = storedDefaults.string(forKey: "settings.onboarding.step") ?? MacSetupStep.welcome.rawValue
        setupSecondMac = storedDefaults.bool(forKey: "settings.onboarding.secondMac")
        globalFeatures = Dictionary(uniqueKeysWithValues: TelunFeature.allCases.map {
            ($0, storedDefaults.object(forKey: "settings.global.\($0.rawValue)") as? Bool ?? !(([.media, .photoSync] as Set<TelunFeature>).union(TelunFeature.optIn).contains($0)))
        })
        var perDevice: [String: [TelunFeature: Bool]] = [:]
        for (key, value) in storedDefaults.dictionaryRepresentation() where key.hasPrefix("settings.device.") {
            guard let enabled = value as? Bool else { continue }
            for feature in TelunFeature.allCases where key.hasSuffix(".\(feature.rawValue)") {
                let id = key
                    .replacingOccurrences(of: "settings.device.", with: "")
                    .replacingOccurrences(of: ".\(feature.rawValue)", with: "")
                if !id.isEmpty { perDevice[id, default: [:]][feature] = enabled }
            }
        }
        deviceFeatures = perDevice
        receiveFolderPath = storedDefaults.string(forKey: "settings.receiveFolderPath")
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Telun", isDirectory: true).path
        syncFolderPath = storedDefaults.string(forKey: "settings.syncFolderPath")
            ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Telun", isDirectory: true).path
        syncDestination = storedDefaults.string(forKey: "settings.syncDestination")
            .flatMap(PhotoSyncDestination.init(rawValue:)) ?? .folderAndPhotos
        refreshLoginItemStatus()
    }

    func setDeviceName(_ value: String) {
        let name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !name.isEmpty else { return }
        defaults.set(name, forKey: "settings.deviceName")
        deviceName = name
    }

    func completeOnboarding() {
        defaults.set(true, forKey: "settings.onboarding.completed")
        hasCompletedOnboarding = true
        setSetupStep(.welcome)
    }

    /// Settings > Setup guide: the guide starts again from its first step.
    func reopenOnboarding() {
        setSetupStep(.welcome)
        defaults.set(false, forKey: "settings.onboarding.completed")
        hasCompletedOnboarding = false
    }

    func setSetupSecondMac(_ second: Bool) {
        defaults.set(second, forKey: "settings.onboarding.secondMac")
        setupSecondMac = second
    }

    func setSetupStep(_ step: MacSetupStep) {
        defaults.set(step.rawValue, forKey: "settings.onboarding.step")
        setupStep = step.rawValue
    }

    func setBleTransportEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.bleTransportKey)
        bleTransportEnabled = enabled
    }

    func setGlobal(_ feature: TelunFeature, enabled: Bool) {
        guard enabled == false || LabsBuild.offers(feature) else { return }   // REL-29
        defaults.set(enabled, forKey: "settings.global.\(feature.rawValue)")
        globalFeatures[feature] = enabled
    }

    func setMacToMacFilesEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.files.macToMac.enabled")
        macToMacFilesEnabled = enabled
    }

    func setQuickActionShown(_ name: String, _ shown: Bool) {
        if shown { hiddenQuickActions.remove(name) } else { hiddenQuickActions.insert(name) }
        defaults.set(Array(hiddenQuickActions).sorted(), forKey: "settings.quickActions.hidden")
    }

    func setNotchIslandEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.notch.enabled")
        notchIslandEnabled = enabled
    }

    func setAutoSendClipboard(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.clipboard.autoSend")
        autoSendClipboard = enabled
    }

    func setRefuseSensitiveClipboard(_ refuse: Bool) {
        defaults.set(refuse, forKey: "settings.clipboard.refuseSensitive")
        refuseSensitiveClipboard = refuse
    }

    func setFileDropCorner(_ corner: String) {
        defaults.set(corner, forKey: "settings.drop.corner")
        fileDropCorner = corner
    }

    func setSuggestWorkingFile(_ suggest: Bool) {
        defaults.set(suggest, forKey: "settings.files.suggestWorking")
        suggestWorkingFile = suggest
    }

    func setPhoneAppsGranted(_ deviceID: String, _ granted: Bool) {
        var phones = phoneAppsPhones
        if granted { phones.insert(deviceID) } else { phones.remove(deviceID) }
        phoneAppsPhones = phones
        defaults.set(phones.sorted(), forKey: "settings.labs.phoneApps.phones")
        if granted { phoneAppsRequests[deviceID] = nil }
    }

    func setPhoneAppsRequest(_ deviceID: String, _ status: PhoneAppsRequestStatus?) {
        phoneAppsRequests[deviceID] = status
    }

    func setScreenShareEnabled(_ enabled: Bool) {
        guard LabsBuild.enabled else { return }   // REL-29
        defaults.set(enabled, forKey: "settings.screenShare.enabled")
        screenShareEnabled = enabled
    }

    func setWebcamEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.labs.webcam")
        webcamEnabled = enabled
    }

    func setCalendarTitlesEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.labs.calendarTitles")
        calendarTitlesEnabled = enabled
    }

    func setWebcamLens(_ lens: String) {
        defaults.set(lens, forKey: "settings.webcam.lens")
        webcamLens = lens
    }

    func setWebcamQuality(_ quality: String) {
        defaults.set(quality, forKey: "settings.webcam.quality")
        webcamQuality = quality
    }

    func setGroupReceivedFiles(_ group: Bool) {
        defaults.set(group, forKey: "settings.files.groupReceived")
        groupReceivedFiles = group
    }

    func setAddReceivedToPhotos(_ add: Bool) {
        defaults.set(add, forKey: "settings.files.addToPhotos")
        addReceivedToPhotos = add
    }

    func setNotchShowsMusic(_ shows: Bool) {
        defaults.set(shows, forKey: "settings.notch.music")
        notchShowsMusic = shows
    }

    func setNotchIslandOnAllDisplays(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.notch.allDisplays")
        notchIslandOnAllDisplays = enabled
    }

    func setNotificationHistoryEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "settings.notificationHistory.enabled")
        notificationHistoryEnabled = enabled
    }

    func setForDevice(_ deviceID: String, feature: TelunFeature, enabled: Bool) {
        defaults.set(enabled, forKey: "settings.device.\(deviceID).\(feature.rawValue)")
        deviceFeatures[deviceID, default: [:]][feature] = enabled
    }

    func isEnabled(_ feature: TelunFeature, for deviceID: String?) -> Bool {
        guard LabsBuild.offers(feature) else { return false }   // REL-29: a release build never turns Remote Start on
        return effectiveFeatureEnabled(
            globalEnabled: globalFeatures[feature] != false,
            deviceEnabled: deviceID.flatMap { deviceFeatures[$0]?[feature] }
        )
    }

    func setDeviceRoutingMode(_ mode: DeviceRoutingMode) {
        defaults.set(mode.rawValue, forKey: "settings.routing.mode")
        deviceRoutingMode = mode
    }

    func setPreferredDevice(_ deviceID: String?) {
        guard preferredDeviceID != deviceID else { return }
        defaults.set(deviceID, forKey: "settings.routing.preferredDeviceID")
        preferredDeviceID = deviceID
    }

    /// One-time: an install from the single-device era keeps routing to its only trusted device.
    /// `trustedDeviceIDs == nil` means the trust state is UNKNOWN (unreadable): the migration neither runs nor is
    /// marked done, so it can still run once the trust state is readable (N4, F1).
    func migratePreferredDevice(trustedDeviceIDs: Set<String>?) {
        guard let trustedDeviceIDs else { return }
        let key = "settings.routing.preferredMigrated"
        let migrated = defaults.bool(forKey: key)
        if let id = DeviceRouting.migratedPreferredDeviceID(stored: preferredDeviceID, migrated: migrated, trustedDeviceIDs: trustedDeviceIDs) {
            setPreferredDevice(id)
        }
        defaults.set(true, forKey: key)
    }

    /// N4: removes every `settings.device.<id>.*` grant of the device, by prefix and under any spelling of the
    /// id (a grant of a feature that no longer exists cannot survive), and the routing reference. `UserDefaults`
    /// has no synchronous, failable write: this is memory plus the preferences daemon, which keeps the value
    /// across an app crash but not guaranteed across a power loss. The trust decision does not depend on it:
    /// the pin is gone (`MacTrustRegistry`), so a stale grant for a deviceId that is not trusted authorizes nothing.
    func removeDevice(_ deviceID: String) {
        let prefix = "settings.device."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let id = key.dropFirst(prefix.count).prefix { $0 != "." }
            if MacTrustRegistry.sameDevice(String(id), deviceID) { defaults.removeObject(forKey: key) }
        }
        deviceFeatures = deviceFeatures.filter { !MacTrustRegistry.sameDevice($0.key, deviceID) }
        if let id = phoneAppsPhones.first(where: { MacTrustRegistry.sameDevice($0, deviceID) }) { setPhoneAppsGranted(id, false) }
        phoneAppsRequests = phoneAppsRequests.filter { !MacTrustRegistry.sameDevice($0.key, deviceID) }
        if let preferred = preferredDeviceID, MacTrustRegistry.sameDevice(preferred, deviceID) { setPreferredDevice(nil) }
    }

    func chooseReceiveFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose where \(ProductName.display) saves received files"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: receiveFolderPath, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defaults.set(url.path, forKey: "settings.receiveFolderPath")
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope) {
            defaults.set(bookmark, forKey: "settings.receiveFolderBookmark")
        }
        receiveFolderPath = url.path
    }

    func receiveDirectoryAccess() -> ReceiveDirectoryAccess {
        if let data = defaults.data(forKey: "settings.receiveFolderBookmark") {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                let scoped = url.startAccessingSecurityScopedResource()
                if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope) {
                    defaults.set(refreshed, forKey: "settings.receiveFolderBookmark")
                }
                return ReceiveDirectoryAccess(url: url, scoped: scoped)
            }
        }
        return ReceiveDirectoryAccess(url: URL(fileURLWithPath: receiveFolderPath, isDirectory: true), scoped: false)
    }

    func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose where \(ProductName.display) saves synced photos & videos"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: syncFolderPath, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defaults.set(url.path, forKey: "settings.syncFolderPath")
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope) {
            defaults.set(bookmark, forKey: "settings.syncFolderBookmark")
        }
        syncFolderPath = url.path
    }

    func setSyncDestination(_ value: PhotoSyncDestination) {
        defaults.set(value.rawValue, forKey: "settings.syncDestination")
        syncDestination = value
    }

    func syncDirectoryAccess() -> ReceiveDirectoryAccess {
        if let data = defaults.data(forKey: "settings.syncFolderBookmark") {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                let scoped = url.startAccessingSecurityScopedResource()
                if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope) {
                    defaults.set(refreshed, forKey: "settings.syncFolderBookmark")
                }
                return ReceiveDirectoryAccess(url: url, scoped: scoped)
            }
        }
        return ReceiveDirectoryAccess(url: URL(fileURLWithPath: syncFolderPath, isDirectory: true), scoped: false)
    }

    /// A flat, append-only list of already-synced asset keys living next to the synced files
    /// themselves — the backstop dedup check so a Mac never re-saves an asset it already has,
    /// even if Android's own local ledger were ever lost (reinstall, data clear).
    private func syncIndexURL(directory: URL) -> URL {
        directory.appendingPathComponent(".telun-sync-index")
    }

    func isAssetSynced(_ assetKey: String, directory: URL) -> Bool {
        syncedAssetKeys(directory: directory).contains(assetKey)
    }

    func markAssetSynced(_ assetKey: String, directory: URL) {
        let url = syncIndexURL(directory: directory)
        guard let data = (assetKey + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    private func syncedAssetKeys(directory: URL) -> Set<String> {
        guard let contents = try? String(contentsOf: syncIndexURL(directory: directory), encoding: .utf8) else { return [] }
        return Set(contents.split(separator: "\n").map(String.init))
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginItemMessage = nil
        } catch {
            loginItemMessage = error.localizedDescription
        }
        refreshLoginItemStatus()
    }

    func refreshLoginItemStatus() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Where a request to use Phone & Messages with a phone stands, until the phone says yes (then the phone is in
/// `phoneAppsPhones`).
enum PhoneAppsRequestStatus: Equatable {
    case waiting(since: Date)
    case declined
    case permissionNeeded
    case unreachable
}
