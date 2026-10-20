import Foundation

/// P5 Media Continuity over BLE (macOS side, decisions only). A phone's player stays usable while
/// its TCP session is gone ONLY if an authenticated BLE link to that same phone exists and media
/// already flowed from it over TCP (MD-10: it is this Mac's media source and media was offered).
/// "Held" is explicit state: at most one phone, set when its session ends and the player is kept,
/// cleared as soon as the player is reset or moves to another phone, the link ends, or media is
/// turned off here. The BLE link never stands in for a TCP session anywhere else.
enum MediaContinuityHold {
    /// The phone's TCP session ended: keep its player (and hold it) instead of clearing it.
    static func keepOnSessionEnd(phone: String, shownFrom: String?, mediaFlowedOverTCP: Bool,
                                 bleLinkReady: Bool, locallyAllowed: Bool) -> Bool {
        shownFrom == phone && mediaFlowedOverTCP && bleLinkReady && locallyAllowed
    }

    /// The phone's BLE link ended: release the hold (and the player, if still shown from it) unless
    /// its TCP session is back or a replacement link is already ready.
    static func releaseOnLinkLost(phone: String, held: String?, tcpConnected: Bool, linkStillReady: Bool) -> Bool {
        held == phone && !tcpConnected && !linkStillReady
    }

    /// Media messages from `sender` over its BLE link: only from the held phone that is still shown.
    static func acceptsOverBle(sender: String, held: String?, shownFrom: String?, bleLinkReady: Bool, locallyAllowed: Bool) -> Bool {
        held == sender && shownFrom == sender && bleLinkReady && locallyAllowed
    }
}
