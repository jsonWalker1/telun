import Foundation
import Network

/// A short token for a connection state, for diagnostics (never the error text).
func transportStateToken(_ state: NWConnection.State) -> String {
    switch state {
    case .setup: "setup"
    case .preparing: "preparing"
    case .waiting: "waiting"
    case .ready: "ready"
    case .failed: "failed"
    case .cancelled: "cancelled"
    @unknown default: "unknown"
    }
}

/// Whether a connection error is macOS refusing local network access (the user has not allowed it in Privacy settings).
func localNetworkPermissionDenied(_ error: NWError) -> Bool {
    switch error {
    case .posix(.EACCES), .dns(-65570): true
    default: false
    }
}
