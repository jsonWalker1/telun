import Foundation

/// P5 Media Continuity over BLE (macOS side, decisions only). A phone's player stays usable while
/// its TCP session is gone ONLY if an authenticated BLE link to that same phone exists and media
/// already flowed from it over TCP (MD-10: it is this Mac's media source and media was offered).
/// "Held" is explicit state: at most one phone, set when its session ends and the player is kept,
/// cleared as soon as the player is reset or moves to another phone, the link ends, or media is
/// turned off here. The BLE link never stands in for a TCP session anywhere else.
enum MediaContinuityHold {
    /// How long a held player waits, unreachable, for its phone's link or session to come back
    /// before it is released. A dropped link (BLE stalls and relinks within seconds) is a temporary
    /// loss of the transport, not the end of the phone's media session.
    static let unreachableGrace: TimeInterval = 60

    /// The path media commands to a phone take now: its session while that reaches the phone, else
    /// its accepted BLE link, else none. An authenticated link that carries nothing is not a path.
    static func path(tcpConnected: Bool, tcpSuspect: Bool, bleAccepted: Bool) -> MediaPath {
        if tcpConnected && !tcpSuspect { return .tcp }
        return bleAccepted ? .ble : .none
    }

    /// The phone's TCP session ended: keep its player (and hold it) instead of clearing it.
    static func keepOnSessionEnd(phone: String, shownFrom: String?, mediaFlowedOverTCP: Bool,
                                 bleLinkReady: Bool, locallyAllowed: Bool) -> Bool {
        shownFrom == phone && mediaFlowedOverTCP && bleLinkReady && locallyAllowed
    }

    /// The phone's BLE link ended and nothing else reaches it (no TCP session, no replacement link):
    /// the held player becomes unreachable - kept for `unreachableGrace`, then released.
    static func releaseOnLinkLost(phone: String, held: String?, tcpConnected: Bool, linkStillReady: Bool) -> Bool {
        held == phone && !tcpConnected && !linkStillReady
    }

    /// Media messages from `sender` over its BLE link: only from the phone whose player is shown, when
    /// it is held - or when its media flowed over TCP and it now uses the link, which the phone does
    /// only once its own TCP session is gone (it is then held at once, without waiting ~30 s for this
    /// Mac's heartbeat). A link alone never creates or revives a player.
    static func acceptsOverBle(sender: String, held: String?, shownFrom: String?, mediaFlowedOverTCP: Bool,
                               bleLinkReady: Bool, locallyAllowed: Bool) -> Bool {
        shownFrom == sender && bleLinkReady && locallyAllowed && (held == sender || mediaFlowedOverTCP)
    }
}

/// Which transport carries media commands to a phone right now (not merely which ones exist).
enum MediaPath: Equatable {
    case tcp
    case ble
    case none
}
