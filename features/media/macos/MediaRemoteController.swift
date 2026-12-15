import AppKit
import CryptoKit
import Foundation

// macOS -> Android half of Media Continuity. Receives whatever Android considers its "primary"
// active MediaSession (Spotify/YouTube/etc.) via media.remote.state, and sends play/pause/toggle/
// next/previous/seek commands back via media.remote.action. This is the counterpart to the
// existing Mac -> Android direction (MediaController.swift), kept as a separate dedicated message
// family so the two directions never collide on the same wire vocabulary or feature semantics.

struct MediaRemoteStatePayload: Codable {
    let version: Int
    let generation: Int64
    let sequence: Int64
    let hasSession: Bool
    var packageName: String? = nil
    var appLabel: String? = nil
    var title: String? = nil
    var artist: String? = nil
    var album: String? = nil
    var playing: Bool = false
    var position: Int64 = 0
    var duration: Int64 = 0
    var playbackSpeed: Double = 1
    var positionTimestamp: Int64 = 0
    var artworkHash: String? = nil
    var artwork: String? = nil
    var capabilities: [String] = []
    var volume: Int? = nil
}

struct MediaRemoteActionPayload: Codable {
    let version: Int
    let requestId: String
    let action: String
    var value: Int64? = nil
    let generation: Int64
}

struct MediaRemoteActionAckPayload: Codable {
    let version: Int
    let requestId: String
    let accepted: Bool
    var reason: String? = nil
}

extension MediaRemoteStatePayload {
    /// Largest media.remote.state plaintext accepted (artwork included), over TCP and BLE alike.
    static let maxBytes = 32_768

    /// The one validation of a received media.remote.state, shared by the TCP and the BLE path:
    /// nil when too large, not decodable or not version 1.
    static func parse(_ plaintext: Data) -> MediaRemoteStatePayload? {
        guard plaintext.count <= maxBytes,
              let payload = try? JSONDecoder().decode(MediaRemoteStatePayload.self, from: plaintext),
              payload.version == 1 else { return nil }
        return payload
    }
}

extension MediaRemoteActionAckPayload {
    /// Largest media.remote.action.ack plaintext accepted (a small fixed-shape JSON object).
    static let maxBytes = 4_096

    /// The one validation of a received media.remote.action.ack, shared by the TCP and the BLE path.
    static func parse(_ plaintext: Data) -> MediaRemoteActionAckPayload? {
        guard plaintext.count <= maxBytes,
              let payload = try? JSONDecoder().decode(MediaRemoteActionAckPayload.self, from: plaintext),
              payload.version == 1 else { return nil }
        return payload
    }
}

/// Newer-state-wins guard for media.remote.state: a state is only applied if its (generation,
/// sequence) is strictly greater than the last accepted one. `reset()` (called on disconnect)
/// clears this so the very next state after a reconnect - whatever its numbers are, since Android's
/// own counters do not reset on reconnect - is always accepted rather than compared against a
/// generation/sequence pair from before the connection restarted.
struct MediaRemoteOrderingGuard {
    private var lastAccepted: (generation: Int64, sequence: Int64)?

    mutating func accept(generation: Int64, sequence: Int64) -> Bool {
        if let last = lastAccepted,
           generation < last.generation || (generation == last.generation && sequence <= last.sequence) {
            return false
        }
        lastAccepted = (generation, sequence)
        return true
    }

    mutating func reset() { lastAccepted = nil }
}

/// Small bounded in-memory cache so re-displaying the same track doesn't re-decode its artwork.
/// Not persisted to disk - artwork is only relevant for the lifetime of one connection/app run.
@MainActor
final class MediaRemoteArtworkCache {
    private var images: [String: NSImage] = [:]
    private var order: [String] = []
    private let limit: Int

    init(limit: Int = 12) { self.limit = limit }

    func image(for hash: String) -> NSImage? { images[hash] }

    @discardableResult
    func store(_ data: Data, hash: String) -> NSImage? {
        if let existing = images[hash] { return existing }
        guard let image = NSImage(data: data) else { return nil }
        images[hash] = image
        order.append(hash)
        while order.count > limit { images.removeValue(forKey: order.removeFirst()) }
        return image
    }

    func reset() {
        images.removeAll()
        order.removeAll()
    }
}

/// Display-facing snapshot of Android's currently reported primary media session. Intentionally
/// has no UI attached in this phase - MediaRemotePopoverView (or Boring Notch, or anything else)
/// can observe `state` once it exists.
struct MediaRemoteState {
    var hasSession = false
    var generation: Int64 = 0
    var packageName: String?
    var appLabel: String?
    var title: String?
    var artist: String?
    var album: String?
    var playing = false
    var position: Int64 = 0
    var duration: Int64 = 0
    var playbackSpeed: Double = 1
    var positionTimestamp: Int64 = 0
    var capabilities: [String] = []
    var artwork: NSImage?
    var volume: Int?
}

/// Extrapolates a live position from a state snapshot without any timer/polling on the sender's
/// side - mirrors MediaContinuityManager.kt's extrapolatedPosition. `nowMs` is epoch millis on this
/// Mac; `positionTimestamp` is epoch millis on Android at the moment it sampled `position`, so this
/// assumes the two clocks are reasonably in sync (true for any NTP-synced phone/Mac), which is
/// adequate for a progress bar even with a few hundred ms of skew.
func extrapolatedPosition(_ state: MediaRemoteState, nowMs: Int64) -> Int64 {
    guard state.playing else { return state.position }
    let ageMs = max(0, nowMs - state.positionTimestamp)
    let raw = state.position + Int64(Double(ageMs) * state.playbackSpeed)
    let upperBound = state.duration > 0 ? state.duration : Int64.max
    return min(max(raw, 0), upperBound)
}

/// MD-10: a peer's `features.update` clears the shown Android player only when that peer is the
/// player's phone and turned media off - never for unrelated feature changes.
func mediaRemoteClearedByFeatureUpdate(capabilities: [String: Bool], peer: String, shownFrom: String?) -> Bool {
    peer == shownFrom && capabilities[BridgeyFeature.media.rawValue] == false
}

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@MainActor
final class MediaRemoteController: ObservableObject {
    @Published private(set) var state = MediaRemoteState()
    @Published private(set) var lastActionRejectedReason: String?
    /// MD-10: the Android device the displayed state came from; commands go back to it only.
    @Published private(set) var deviceID: String?
    var allowed: () -> Bool = { false }
    /// The command's requestId when it was handed to a route (the phone's session or its BLE link),
    /// nil when nothing was sent.
    var sendAction: (_ action: String, _ value: Int64?, _ generation: Int64, _ deviceID: String?) -> String? = { _, _, _, _ in nil }

    /// The last command until its RESULT is seen. Sent is not done, and an ack is not done either: the
    /// phone acks once the command reached its player; only a later state shows what happened.
    struct PendingCommand: Equatable {
        let token: UUID
        let requestID: String
        let action: String
        /// The playing state this command should lead to (play/pause/toggle), nil for others.
        let expectedPlaying: Bool?
        var acknowledged = false
    }
    @Published private(set) var pending: PendingCommand?
    /// Diagnostics of command results (event, outcome) - action names only.
    var reportResult: (_ event: String, _ outcome: String) -> Void = { _, _ in }
    /// How long a command may stay without a visible result before the panel says so.
    var resultTimeout: TimeInterval = 4
    var scheduleResultCheck: (TimeInterval, @escaping () -> Void) -> Void = { delay, check in
        nonisolated(unsafe) let check = check   // scheduled and run on the main thread
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { check() }
    }

    /// Playing as the panel shows it: the expected result of a pending play/pause/toggle until the
    /// phone's state confirms it or the check runs out (never a result that was not seen).
    var displayPlaying: Bool { pending?.expectedPlaying ?? state.playing }

    private var ordering = MediaRemoteOrderingGuard()
    private let artworkCache = MediaRemoteArtworkCache()

    /// True when the state was APPLIED (shown); false when it was refused (not allowed, another
    /// phone's "nothing here", or older than what is shown). Received is not the same as applied.
    @discardableResult
    func receive(_ payload: MediaRemoteStatePayload, from deviceID: String? = nil) -> Bool {
        guard allowed() else { return false }
        if let deviceID, deviceID != self.deviceID {
            // Another phone's "nothing here" (e.g. it targets another Mac) never hides the player
            // of the phone that is shown.
            if !payload.hasSession && state.hasSession { return false }
            // Another phone's counters are unrelated to the previous phone's, and its state says
            // nothing about a command sent to the previous one.
            ordering.reset()
            pending = nil
        }
        guard ordering.accept(generation: payload.generation, sequence: payload.sequence) else {
            NSLog("MEDIA remote state rejected as stale generation=%lld sequence=%lld", payload.generation, payload.sequence)
            return false
        }
        var artwork: NSImage?
        if let hash = payload.artworkHash {
            if let encoded = payload.artwork, let data = Data(base64Encoded: encoded), sha256Hex(data) == hash {
                artwork = artworkCache.store(data, hash: hash)
            } else {
                artwork = artworkCache.image(for: hash)
            }
        }
        if let deviceID { self.deviceID = deviceID }
        // The phone answers again: "it can't be reached" no longer holds.
        if lastActionRejectedReason == "unreachable" { lastActionRejectedReason = nil }
        defer { confirmPendingIfDone() }
        state = MediaRemoteState(
            hasSession: payload.hasSession,
            generation: payload.generation,
            packageName: payload.packageName,
            appLabel: payload.appLabel,
            title: payload.title,
            artist: payload.artist,
            album: payload.album,
            playing: payload.playing,
            position: payload.position,
            duration: payload.duration,
            playbackSpeed: payload.playbackSpeed,
            positionTimestamp: payload.positionTimestamp,
            capabilities: payload.capabilities,
            artwork: artwork,
            volume: payload.volume
        )
        NSLog(
            "MEDIA remote state received hasSession=%@ package=%@ title=%@ artist=%@ playing=%@ position=%lld duration=%lld generation=%lld sequence=%lld artworkHash=%@ volume=%@",
            String(payload.hasSession), payload.packageName ?? "-", payload.title ?? "-", payload.artist ?? "-",
            String(payload.playing), payload.position, payload.duration, payload.generation, payload.sequence,
            payload.artworkHash ?? "-", payload.volume.map(String.init) ?? "-"
        )
        return true
    }

    func command(_ action: String, value: Int64? = nil) {
        guard allowed(), state.hasSession else { return }
        // A second toggle while one is pending aims at the opposite of what the panel shows now.
        let shownPlaying = displayPlaying
        guard let requestID = sendAction(action, value, state.generation, deviceID) else {
            // No route to the phone right now: nothing was sent, and nothing pretends it was.
            NSLog("MEDIA command not sent action=%@ reason=unreachable", action)
            pending = nil
            lastActionRejectedReason = "unreachable"
            return
        }
        NSLog("MEDIA command sent action=%@ generation=%lld", action, state.generation)
        lastActionRejectedReason = nil
        let expected: Bool? = switch action {
        case "toggle": !shownPlaying
        case "play": true
        case "pause": false
        default: nil
        }
        let token = UUID()
        pending = PendingCommand(token: token, requestID: requestID, action: action, expectedPlaying: expected)
        scheduleResultCheck(resultTimeout) { [weak self] in self?.resultCheckDue(token) }
    }

    func receiveAck(_ payload: MediaRemoteActionAckPayload) {
        NSLog("MEDIA action ack requestId=%@ accepted=%@ reason=%@", payload.requestId, String(payload.accepted), payload.reason ?? "-")
        reportResult("remote_action_ack", payload.accepted ? "accepted" : (payload.reason ?? "rejected"))
        // Only the ack of the pending command counts for it; a late ack of an earlier one changes nothing.
        guard pending == nil || pending?.requestID == payload.requestId else { return }
        lastActionRejectedReason = payload.accepted ? nil : (payload.reason ?? "rejected")
        if payload.accepted { pending?.acknowledged = true } else { pending = nil }
    }

    /// A state that shows the expected playing state confirms the command; for commands without one
    /// (next, seek, volume) any state after the ack does.
    private func confirmPendingIfDone() {
        guard let pending else { return }
        let done = pending.expectedPlaying.map { state.playing == $0 } ?? pending.acknowledged
        if done {
            NSLog("MEDIA command result confirmed action=%@", pending.action)
            reportResult("remote_action_result", "confirmed")
            self.pending = nil
        }
    }

    private func resultCheckDue(_ token: UUID) {
        guard let pending, pending.token == token else { return }
        // Acked but no change: the player ignored it. No ack at all: it never reached the phone.
        lastActionRejectedReason = pending.acknowledged ? "not_applied" : "no_response"
        NSLog("MEDIA command result missing action=%@ reason=%@", pending.action, lastActionRejectedReason ?? "-")
        reportResult("remote_action_result", lastActionRejectedReason ?? "missing")
        self.pending = nil
    }

    func reset() {
        NSLog("MEDIA remote state cleared (disconnect/reset)")
        ordering.reset()
        artworkCache.reset()
        state = MediaRemoteState()
        lastActionRejectedReason = nil
        pending = nil
        deviceID = nil
    }

    /// MD-10: clears only when the displayed state came from `deviceID` (its session ended or it
    /// turned media off); another device's state stays.
    func reset(deviceID: String) {
        guard self.deviceID == deviceID else { return }
        reset()
    }
}
