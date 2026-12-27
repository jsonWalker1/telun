import Foundation
import notify
import WidgetKit

/// PROD-57: the Control Center toggles (TelunControls.appex, macOS 26+) and Telun.app share two small files in the
/// app group container: `controls-state.json` (written here, read by the toggles) and `controls-request.json` (written
/// by a toggle, applied here). A toggle posts `requestNotification` after writing; the app reloads the controls after
/// every state change, also after a request it did not apply, so a toggle never stays in a state the app refused.
/// The group comes from Info.plist `TelunAppGroup`, set by build-app.sh from the signing team; without it (tests,
/// ad-hoc builds) there is no bridge and the controls show Telun as unavailable.
final class ControlCenterBridge {
    static let requestNotification = "dev.telun.mac.controls.request"

    struct State: Codable, Equatable {
        var available: Bool
        var connected: Bool
        var bluetoothOnly: Bool
        var phoneName: String?
        /// The phone rings because this Mac asked it to (Find Phone).
        var ringing: Bool
    }

    struct Request: Codable {
        /// "connection", "bluetoothOnly" or "ring" (a toggle, `value` is its new state), or "action" (a notch quick action).
        var control: String
        var value: Bool
        var at: Double
        /// For "action": one of `actions`.
        var action: String?
    }

    /// The quick actions a Control Center button may ask for (TelunAction in the extension).
    static let actions: Set<String> = ["clipboard", "link", "call", "files", "screen", "webcam"]

    private let container: URL
    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var published: State?
    private var lastRequestAt: Double = 0

    init?(onRequest: @escaping (Request) -> Void) {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TelunAppGroup") as? String, !group.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.container = container
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        notify_register_dispatch(Self.requestNotification, &token, .main) { [weak self] _ in
            guard let self, let request = self.takeRequest() else { return }
            onRequest(request)
        }
    }

    deinit { if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) } }

    /// Writes the state for the toggles; reloads them when it changed or when `force` (after a request).
    func publish(_ state: State, force: Bool = false) {
        guard force || state != published else { return }
        published = state
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: container.appendingPathComponent("controls-state.json"), options: .atomic)
        }
        if #available(macOS 26.0, *) { ControlCenter.shared.reloadAllControls() }
    }

    /// The pending request, once: a stale or repeated one (older than 10 s, or not newer than the last) is dropped.
    private func takeRequest() -> Request? {
        let url = container.appendingPathComponent("controls-request.json")
        guard let data = try? Data(contentsOf: url), data.count <= 512,
              let request = try? JSONDecoder().decode(Request.self, from: data) else { return nil }
        try? FileManager.default.removeItem(at: url)
        let now = Date().timeIntervalSince1970
        guard request.at > lastRequestAt, abs(now - request.at) < 10,
              ["connection", "bluetoothOnly", "ring", "action"].contains(request.control),
              request.control != "action" || request.action.map(Self.actions.contains) == true else { return nil }
        lastRequestAt = request.at
        return request
    }
}
