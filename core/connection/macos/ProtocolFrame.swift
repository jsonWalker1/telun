import Foundation

let maximumProtocolFrameBytes = 65_536

/// One line of the session protocol as a message. A frame that is empty, larger than `maximumProtocolFrameBytes`, not
/// JSON, or without a usable `kind` and `sessionId` throws.
func decodeProtocolMessage(_ data: Data) throws -> PairingMessage {
    guard !data.isEmpty, data.count <= maximumProtocolFrameBytes else { throw PairingError.invalidMessage }
    let message = try JSONDecoder().decode(PairingMessage.self, from: data)
    guard (1...64).contains(message.kind.utf8.count), (1...128).contains(message.sessionId.utf8.count) else {
        throw PairingError.invalidMessage
    }
    return message
}
