import AppKit
import Combine
import Foundation
import IOKit.hid
import MediaPlayer

/// Precedence when both sides have something loaded: whichever is actually playing wins, Mac-native
/// breaking ties (it's what's audibly coming out of this Mac); otherwise whichever has *any* loaded
/// session (see `pausedPhoneFirst` for which first). Deliberately dumb and stated up front, not
/// "smart" auto-switching.
///
/// With the active tap the phone's paused session ranks above a paused Mac player, because a Mac "session" is only an
/// open player with a track loaded - Music opened by the media key itself (macOS launches it when
/// no app is Now Playing) used to take every later key away from the phone shown in Bridgey.
///
/// A free function rather than a method so the precedence rule is testable without constructing
/// real MediaController/MediaRemoteController instances.
///
/// `pausedPhoneFirst` is set only while the active tap runs: it can keep the key from macOS. With
/// the passive monitor macOS acts on the key as well, so the paused Mac player keeps precedence
/// there (else both would start playing).
func preferMacNativeMediaSource(macPlaying: Bool, macHasSession: Bool, androidPlaying: Bool, androidHasSession: Bool,
                                pausedPhoneFirst: Bool = false) -> Bool {
    if macPlaying { return true }
    if androidPlaying { return false }
    if pausedPhoneFirst && androidHasSession { return false }
    if macHasSession { return true }
    if androidHasSession { return false }
    return true
}

/// What the active media-key tap does with one key event.
enum MediaKeyRoute: Equatable {
    /// Consumed (macOS never sees it, so it cannot also toggle or launch Music) and sent to the phone.
    case remote
    /// Left to macOS exactly as without Bridgey: native Now Playing, or launching Music.
    case passThrough
}

/// The tap's decision: a media key belongs to the phone while its player is the valid remote target
/// (shown - which the lifecycle guarantees only for the target phone, kept at most for the
/// unreachable grace after both transports dropped - Media allowed here, and the Mac's own playback
/// not taking precedence). It is then consumed even if the phone is momentarily unreachable: the
/// command is reported as not sent, never silently handed to Music. No valid target, another key or
/// Mac audio playing: passed through untouched.
func mediaKeyRoute(isMediaKey: Bool, remoteTarget: Bool, remoteAllowed: Bool, preferMacNative: Bool) -> MediaKeyRoute {
    guard isMediaKey, remoteTarget, remoteAllowed, !preferMacNative else { return .passThrough }
    return .remote
}

/// Real hardware media keys (a keyboard's dedicated Play/Pause/Next/Previous, or the Touch Bar
/// equivalents) arrive as NSEvent.systemDefined events with subtype 8 (NX_SUBTYPE_AUX_CONTROL_BUTTONS)
/// - not as MPRemoteCommandCenter commands. MPRemoteCommandCenter/MPNowPlayingInfoCenter is macOS's
/// "Now Playing" *election* system: the OS routes hardware keys to whichever app it currently
/// considers Now Playing, and a menu-bar-only (LSUIElement) app with no other media app around was
/// never reliably elected - confirmed on real hardware: it only worked when Music.app/Spotify was
/// also running, i.e. Bridgey was piggybacking on *their* eligibility, not receiving keys in its own
/// right. Reading the raw systemDefined event sidesteps that election entirely: it is delivered to
/// every process with a global monitor active, regardless of what else is running.
///
/// This does require the user to grant Input Monitoring (Privacy & Security > Input Monitoring) -
/// a real, new permission, not a private API or workaround. There is no lighter-weight standard
/// mechanism that actually satisfies "works with zero Mac-native media app present"; this project's
/// own `docs/architecture.md` should note the trade-off. `MPNowPlayingInfoCenter.nowPlayingInfo` is
/// still published (see `updateNowPlayingInfo`) purely so Control Center's Now Playing widget shows
/// something - no commands are registered against it, so it cannot double-dispatch alongside the
/// event tap below.
private let mediaKeySystemDefinedSubtype: Int16 = 8
private let mediaKeyCodePlayPause: Int32 = 16
private let mediaKeyCodeNext: Int32 = 17
private let mediaKeyCodePrevious: Int32 = 18
private let mediaKeyCodeFastForward: Int32 = 19
private let mediaKeyCodeRewind: Int32 = 20
private let mediaKeyStateDown: Int = 0x0A
private let mediaKeyCodes: Set<Int32> = [mediaKeyCodePlayPause, mediaKeyCodeNext, mediaKeyCodePrevious, mediaKeyCodeFastForward, mediaKeyCodeRewind]
/// NX_SYSDEFINED: the CGEventType of media-key events (not in the Swift enum).
private let systemDefinedEventType = CGEventType(rawValue: 14)!

/// The key code and down state of a systemDefined media-key event, nil for any other event.
func mediaKeyEvent(subtype: Int16, data1: Int) -> (keyCode: Int32, down: Bool, isRepeat: Bool)? {
    guard subtype == mediaKeySystemDefinedSubtype else { return nil }
    let keyCode = Int32((data1 & 0xFFFF_0000) >> 16)
    guard mediaKeyCodes.contains(keyCode) else { return nil }
    return (keyCode, (data1 & 0x0000_FF00) >> 8 == mediaKeyStateDown, data1 & 0x1 == 1)
}

@MainActor
final class GlobalMediaCommandCenter {
    private let mediaRemote: MediaRemoteController
    private let mediaController: MediaController
    private let remoteRoutable: () -> Bool
    /// Diagnostics (event, outcome) - no key content beyond which route a press took.
    private let record: (_ event: String, _ outcome: String) -> Void
    private var cancellables: Set<AnyCancellable> = []
    private var globalMonitor: Any?
    /// Active tap (needs Accessibility): can consume a media key meant for the phone. Without it the
    /// passive global monitor is used, which can only observe.
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    /// Key codes whose down was consumed: their up/repeat events are consumed too.
    private var consumedKeyCodes: Set<Int32> = []
    private var lastHandledKeyCode: Int32?
    private var lastHandledAt: Date?

    init(mediaRemote: MediaRemoteController, mediaController: MediaController, remoteRoutable: @escaping () -> Bool = { true },
         record: @escaping (_ event: String, _ outcome: String) -> Void = { _, _ in }) {
        self.mediaRemote = mediaRemote
        self.mediaController = mediaController
        self.remoteRoutable = remoteRoutable
        self.record = record
        startHardwareKeyTap()
        mediaRemote.$state
            .combineLatest(mediaController.$snapshot)
            .sink { [weak self] _, _ in self?.updateNowPlayingInfo() }
            .store(in: &cancellables)
        updateNowPlayingInfo()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap) // userInfo is an unretained self
        }
        if let eventTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes) }
    }

    /// Whether macOS currently grants the Input Monitoring access the hardware-key tap needs.
    static var hardwareKeyAccessGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Triggers the system consent prompt (only has an effect the first time; once denied, the user
    /// must flip it on in System Settings themselves - `openInputMonitoringSettings()` gets them there).
    static func requestHardwareKeyAccess() {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func openInputMonitoringSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Global-monitor-only, deliberately: an earlier version also registered a *local* monitor
    /// (for the case where Bridgey's own popover happened to be key), but systemDefined media-key
    /// events are broadcast rather than routed to a single "key" window the way normal keystrokes
    /// are - with the popover open, both monitors fired for the same physical key press, causing a
    /// double toggle (start, then immediately pause again) and a double skipToNext (which some
    /// players, including YouTube, surface as a transient "can't play this content" error rather
    /// than silently landing two tracks over). The global monitor alone reliably receives these
    /// events regardless of what's frontmost, so the local monitor was redundant, not additive.
    ///
    /// With Accessibility granted an active tap replaces the monitor (never both: one press, one
    /// dispatch). It consumes a key only when it goes to the phone (`mediaKeyRoute`); every other
    /// key event passes through, so macOS's own media-key behaviour is unchanged.
    private func startHardwareKeyTap() {
        if startEventTap() {
            record("media_keys_mode", "tap")
            return
        }
        // Without the tap macOS also acts on every key (and may open Music): visible in diagnostics.
        record("media_keys_mode", AXIsProcessTrusted() ? "monitor_only_tap_failed" : "monitor_only_no_accessibility")
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
            guard let self else { return }
            // Accessibility granted since launch: switch to the tap from the next press on.
            if AXIsProcessTrusted(), self.startEventTap() {
                if let monitor = self.globalMonitor { NSEvent.removeMonitor(monitor) }
                self.globalMonitor = nil
                self.record("media_keys_mode", "tap")
            }
            if let key = mediaKeyEvent(subtype: event.subtype.rawValue, data1: event.data1), key.down, !key.isRepeat {
                self.record("media_key", "monitor_macos_also_acts")
            }
            self.handle(event)
        }
    }

    private func startEventTap() -> Bool {
        guard eventTap == nil, AXIsProcessTrusted() else { return false }
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let center = Unmanaged<GlobalMediaCommandCenter>.fromOpaque(userInfo).takeUnretainedValue()
            // The source is on the main run loop, so this runs on the main thread.
            return MainActor.assumeIsolated { center.tapped(type: type, event: event) }
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventMask(systemDefinedEventType.rawValue),
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventTapSource = source
        return true
    }

    private func tapped(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == systemDefinedEventType, let nsEvent = NSEvent(cgEvent: event),
              let key = mediaKeyEvent(subtype: nsEvent.subtype.rawValue, data1: nsEvent.data1) else {
            return Unmanaged.passUnretained(event)
        }
        guard key.down else {
            // The up of a consumed press is consumed too; any other passes.
            if consumedKeyCodes.remove(key.keyCode) != nil { return nil }
            return Unmanaged.passUnretained(event)
        }
        if key.isRepeat {
            // A repeat follows its press: consumed with it, or left to macOS with it.
            return consumedKeyCodes.contains(key.keyCode) ? nil : passThrough(nsEvent, event)
        }
        let route = mediaKeyRoute(isMediaKey: true, remoteTarget: mediaRemote.state.hasSession,
                                  remoteAllowed: mediaRemote.allowed(), preferMacNative: preferMacNative)
        guard route == .remote else {
            consumedKeyCodes.remove(key.keyCode)
            record("media_key", mediaRemote.state.hasSession && preferMacNative ? "mac_native" : "macos")
            return passThrough(nsEvent, event)
        }
        record("media_key", remoteRoutable() ? "phone" : "phone_unreachable")
        consumedKeyCodes.insert(key.keyCode)
        handle(nsEvent)
        return nil
    }

    /// macOS gets the key as without the tap, and Bridgey dispatches it as the passive monitor did
    /// (Mac-native player commands), so a key that is not the phone's behaves exactly as before.
    private func passThrough(_ nsEvent: NSEvent, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        handle(nsEvent)
        return Unmanaged.passUnretained(event)
    }

    func handle(_ event: NSEvent) {
        guard let key = mediaKeyEvent(subtype: event.subtype.rawValue, data1: event.data1), key.down else { return }
        let keyCode = key.keyCode
        // Belt-and-suspenders against any other source of duplicate delivery (some keyboard/macOS
        // combinations are known to occasionally redeliver the same physical press): the same key
        // code within 250ms is treated as one press, not two.
        let now = Date()
        if let lastHandledKeyCode, let lastHandledAt, lastHandledKeyCode == keyCode, now.timeIntervalSince(lastHandledAt) < 0.25 {
            return
        }
        lastHandledKeyCode = keyCode
        lastHandledAt = now
        switch keyCode {
        case mediaKeyCodePlayPause: dispatch("toggle")
        case mediaKeyCodeNext: dispatch("next")
        case mediaKeyCodePrevious: dispatch("previous")
        // User 2026-11-25: Apple keyboards send ⏩/⏪ (F9/F7) as fast-forward/rewind codes; a press
        // means the next/previous track, as in Music and Spotify - not a 15 s jump.
        case mediaKeyCodeFastForward: dispatch("next")
        case mediaKeyCodeRewind: dispatch("previous")
        default: break
        }
    }

    /// True when Mac-native playback should receive the command. Relies on an existing invariant
    /// rather than re-checking feature flags here: both `mediaRemote.state` and
    /// `mediaController.snapshot` already reset to empty/no-session whenever Media is turned off or
    /// disconnected (see MediaRemoteController.reset()/MediaController.reset()), so the emptiness
    /// checks below already make every command a safe no-op in that case.
    private var preferMacNative: Bool {
        preferMacNativeMediaSource(
            macPlaying: mediaController.snapshot.playing,
            macHasSession: mediaController.player != .off && !mediaController.snapshot.title.isEmpty,
            androidPlaying: mediaRemote.state.playing,
            androidHasSession: mediaRemote.state.hasSession,
            pausedPhoneFirst: eventTap != nil
        )
    }

    func dispatch(_ action: String) {
        if preferMacNative {
            guard mediaController.player != .off, !mediaController.snapshot.title.isEmpty else { return }
            mediaController.command(action: action, value: "", completion: { _ in })
        } else {
            guard mediaRemote.state.hasSession else { return }
            mediaRemote.command(action)
        }
    }

    func dispatchSeek(forwardBy seconds: Int) {
        if preferMacNative {
            guard mediaController.player != .off, !mediaController.snapshot.title.isEmpty else { return }
            let target = max(0, mediaController.snapshot.position + seconds)
            mediaController.command(action: "seek", value: String(target), completion: { _ in })
            return
        }
        guard mediaRemote.state.hasSession, mediaRemote.state.capabilities.contains("seek") else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let currentMs = extrapolatedPosition(mediaRemote.state, nowMs: nowMs)
        let targetMs = max(0, currentMs + Int64(seconds) * 1000)
        mediaRemote.command("seek", value: targetMs)
    }

    /// Publishes to Control Center's Now Playing widget for visual display only - no
    /// MPRemoteCommandCenter targets are registered, so this can never double-dispatch alongside
    /// the hardware-key tap above.
    private func updateNowPlayingInfo() {
        var info: [String: Any] = [:]
        var playing = false
        if preferMacNative, mediaController.player != .off, !mediaController.snapshot.title.isEmpty {
            let snapshot = mediaController.snapshot
            playing = snapshot.playing
            info[MPMediaItemPropertyTitle] = snapshot.title
            info[MPMediaItemPropertyArtist] = snapshot.artist
            info[MPMediaItemPropertyPlaybackDuration] = Double(snapshot.duration)
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(snapshot.position)
            info[MPNowPlayingInfoPropertyPlaybackRate] = snapshot.playing ? 1.0 : 0.0
            if let data = snapshot.artwork.flatMap({ Data(base64Encoded: $0) }), let image = NSImage(data: data) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            }
        } else if mediaRemote.state.hasSession {
            let snapshot = mediaRemote.state
            playing = snapshot.playing
            info[MPMediaItemPropertyTitle] = snapshot.title ?? ""
            info[MPMediaItemPropertyArtist] = snapshot.artist ?? ""
            info[MPMediaItemPropertyPlaybackDuration] = Double(snapshot.duration) / 1000
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(extrapolatedPosition(snapshot, nowMs: nowMs)) / 1000
            info[MPNowPlayingInfoPropertyPlaybackRate] = snapshot.playing ? snapshot.playbackSpeed : 0.0
            if let image = snapshot.artwork {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info.isEmpty ? nil : info
        MPNowPlayingInfoCenter.default().playbackState = info.isEmpty ? .stopped : (playing ? .playing : .paused)
    }
}
