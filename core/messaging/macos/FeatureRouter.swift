import Foundation

/// UP-3 on the Mac, the same contract as `FeatureRouter.kt`: the checks every feature message repeated after the
/// handshake, in one place. A feature registers its kinds once and gets a checked `Inbound`; the `receive` switch
/// keeps the kinds nobody registered ([.notMine]).
///
/// A message that fails a check is dropped, never a reason to end the session (audit A/B; the caller counts it). What
/// a kind carries is the registration's `delivery`, not code in each handler. A handler's `PairingError` counts as a
/// failed check; any other error it throws reaches the caller.
///
/// Generic over the session so the checks run without the coordinator (the tests use a stub).
final class FeatureRouter<Session> {
    /// What a kind carries: a [payload] (sender, this session, a new message id, base64 body), or only a [signal]
    /// (sender and this session; the handler reads what it needs from the message).
    enum Delivery { case payload, signal }

    /// A checked message. `payload` is empty for a signal.
    struct Inbound {
        let session: Session
        let sender: String
        let message: PairingMessage
        let payload: Data
    }

    enum Outcome: Equatable {
        /// No route for this kind: the `switch` still handles it.
        case notMine
        case handled
        /// Not for this session, gated off, a repeat or without an id: ignored silently, never counted.
        case dropped
        /// A message that failed its checks: the caller drops it and counts it, the session stays.
        case invalid(String)
    }

    private struct Route {
        let delivery: Delivery
        let gate: ((Session) -> Bool)?
        let handle: (Inbound) throws -> Void
    }

    private var routes: [String: Route] = [:]
    private let sessionID: (Session) -> String
    private let connectedSender: (Session) -> String?
    private let acceptMessageID: (Session, String) -> Bool

    init(sessionID: @escaping (Session) -> String,
         connectedSender: @escaping (Session) -> String?,
         acceptMessageID: @escaping (Session, String) -> Bool) {
        self.sessionID = sessionID
        self.connectedSender = connectedSender
        self.acceptMessageID = acceptMessageID
    }

    var kinds: Set<String> { Set(routes.keys) }

    /// `gate` runs first, before anything is consumed: false drops the message (a replay id stays unused). It may
    /// act, for instance answer with our feature state.
    func register(_ kinds: String..., delivery: Delivery = .payload, gate: ((Session) -> Bool)? = nil,
                  handle: @escaping (Inbound) throws -> Void) {
        for kind in kinds {
            precondition(!kind.hasPrefix("pairing.") && !kind.hasPrefix("qrpair."), "handshake kinds stay with the session")
            precondition(routes[kind] == nil, "\(kind) registered twice")
            routes[kind] = Route(delivery: delivery, gate: gate, handle: handle)
        }
    }

    /// Rethrows what a handler throws; the caller treats it like any error in `receive`.
    func dispatch(_ message: PairingMessage, in session: Session) throws -> Outcome {
        guard let route = routes[message.kind] else { return .notMine }
        if let gate = route.gate, !gate(session) { return .dropped }
        guard let sender = connectedSender(session), message.sessionId == sessionID(session) else {
            return .dropped
        }
        var payload = Data()
        if route.delivery == .payload {
            // As on Android: a message without a usable id, or a repeat (a retransmission), is ignored and never counted.
            guard let messageID = message.messageId, !messageID.isEmpty, messageID.count <= 64 else { return .dropped }
            guard acceptMessageID(session, messageID) else { return .dropped }
            guard let body = openPlainPayload(message) else { return .invalid("bad payload") }
            payload = body
        }
        do {
            try route.handle(Inbound(session: session, sender: sender, message: message, payload: payload))
        } catch let error as PairingError {
            return .invalid("handler rejected the payload: \(error)")
        }
        return .handled
    }
}
