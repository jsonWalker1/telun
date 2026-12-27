import AppIntents
import Foundation
import notify
import SwiftUI
import WidgetKit

/// PROD-57: Telun in Control Center (macOS 26+): two on/off toggles and the notch quick actions as buttons, all for the
/// phone Telun.app routes to. The toggles' state comes
/// from `controls-state.json` in the app group container (written by Telun.app, ControlCenterBridge); switching a
/// toggle writes `controls-request.json` and posts a Darwin notification, the app applies it (asking first when that
/// would share again) and reloads the controls. Built with swiftc by build-app.sh, no Xcode project.
enum TelunShared {
    struct State: Codable {
        var available: Bool
        var connected: Bool
        var bluetoothOnly: Bool
        var phoneName: String?
        /// The phone rings because this Mac asked it to (Find Phone); missing in a state written by an older app.
        var ringing: Bool?
    }

    static var container: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TelunAppGroup") as? String, !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    static func state() -> State {
        guard let url = container?.appendingPathComponent("controls-state.json"), let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else {
            return State(available: false, connected: false, bluetoothOnly: false, phoneName: nil, ringing: nil)
        }
        return state
    }

    static func request(_ control: String, _ value: Bool, action: String? = nil) {
        guard let url = container?.appendingPathComponent("controls-request.json") else { return }
        var request: [String: Any] = ["control": control, "value": value, "at": Date().timeIntervalSince1970]
        if let action { request["action"] = action }
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return }
        try? data.write(to: url, options: .atomic)
        notify_post("dev.telun.mac.controls.request")
    }
}

// Off while Telun.app is not running or has no phone (`available` false): nothing would apply a switch then.
struct ConnectionValue: ControlValueProvider {
    var previewValue: Bool { true }
    func currentValue() async throws -> Bool { let state = TelunShared.state(); return state.available && state.connected }
}

struct BluetoothOnlyValue: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { let state = TelunShared.state(); return state.available && state.bluetoothOnly }
}

struct RingingValue: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { let state = TelunShared.state(); return state.available && (state.ringing ?? false) }
}

struct SetFindPhoneIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Find Phone"
    @Parameter(title: "Ringing") var value: Bool
    func perform() async throws -> some IntentResult {
        TelunShared.request("ring", value)
        return .result()
    }
}

struct SetConnectionIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Connect Phone"
    @Parameter(title: "Connected") var value: Bool
    func perform() async throws -> some IntentResult {
        TelunShared.request("connection", value)
        return .result()
    }
}

struct SetBluetoothOnlyIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Bluetooth Only"
    @Parameter(title: "Bluetooth Only") var value: Bool
    func perform() async throws -> some IntentResult {
        TelunShared.request("bluetoothOnly", value)
        return .result()
    }
}

struct ConnectionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.telun.mac.controls.connection", provider: ConnectionValue()) { isOn in
            ControlWidgetToggle("Telun", isOn: isOn, action: SetConnectionIntent()) { on in
                Label(on ? "Connected" : "Disconnected", systemImage: on ? "iphone.radiowaves.left.and.right" : "iphone.slash")
            }
        }
        .displayName("Telun Connect")
        .description("Connect or disconnect your phone.")
    }
}

struct BluetoothOnlyControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.telun.mac.controls.bluetoothOnly", provider: BluetoothOnlyValue()) { isOn in
            ControlWidgetToggle("Bluetooth Only", isOn: isOn, action: SetBluetoothOnlyIntent()) { on in
                Label(on ? "On" : "Off", systemImage: "dot.radiowaves.left.and.right")
            }
        }
        .displayName("Telun Bluetooth Only")
        .description("Keep your phone on Bluetooth only, or back to Automatic.")
    }
}

/// Find Phone as a toggle: on rings the phone, off stops it; it shows whether the phone rings.
struct FindPhoneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.telun.mac.controls.ring", provider: RingingValue()) { isOn in
            ControlWidgetToggle("Find Phone", isOn: isOn, action: SetFindPhoneIntent()) { on in
                Label(on ? "Ringing" : "Off", systemImage: on ? "bell.and.waves.left.and.right.fill" : "bell.and.waves.left.and.right")
            }
        }
        .displayName("Telun Find Phone")
        .description("Ring your phone, and stop it again.")
    }
}

/// The notch quick actions as Control Center buttons; each acts on the phone Telun.app routes to. The raw values are
/// ControlCenterBridge.actions in the app.
enum TelunAction: String, AppEnum {
    case clipboard, link, call, files, screen, webcam

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Telun Action"
    static let caseDisplayRepresentations: [TelunAction: DisplayRepresentation] = [
        .clipboard: "Send Clipboard", .link: "Send Link", .call: "Call from Clipboard",
        .files: "Send Files", .screen: "Screen Share", .webcam: "Phone Webcam",
    ]

    var title: String {
        switch self {
        case .clipboard: "Send Clipboard"
        case .link: "Send Link"
        case .call: "Call from Clipboard"
        case .files: "Send Files"
        case .screen: "Screen Share"
        case .webcam: "Phone Webcam"
        }
    }

    var symbol: String {
        switch self {
        case .clipboard: "doc.on.clipboard"
        case .link: "link"
        case .call: "phone.arrow.up.right"
        case .files: "doc.badge.arrow.up"
        case .screen: "rectangle.on.rectangle"
        case .webcam: "web.camera"
        }
    }
}

struct RunTelunActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Telun Action"
    @Parameter(title: "Action") var action: TelunAction
    init() {}
    init(_ action: TelunAction) { self.action = action }
    func perform() async throws -> some IntentResult {
        TelunShared.request("action", true, action: action.rawValue)
        return .result()
    }
}

private func actionControl(_ action: TelunAction) -> some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "dev.telun.mac.controls.\(action.rawValue)") {
        ControlWidgetButton(action: RunTelunActionIntent(action)) {
            Label(action.title, systemImage: action.symbol)
        }
    }
    .displayName(LocalizedStringResource(stringLiteral: "Telun \(action.title)"))
}

struct ClipboardControl: ControlWidget { var body: some ControlWidgetConfiguration { actionControl(.clipboard) } }
struct LinkControl: ControlWidget { var body: some ControlWidgetConfiguration { actionControl(.link) } }
struct CallControl: ControlWidget { var body: some ControlWidgetConfiguration { actionControl(.call) } }
struct FilesControl: ControlWidget { var body: some ControlWidgetConfiguration { actionControl(.files) } }
struct ScreenShareControl: ControlWidget { var body: some ControlWidgetConfiguration { actionControl(.screen) } }
struct WebcamControl: ControlWidget { var body: some ControlWidgetConfiguration { actionControl(.webcam) } }

@main
struct TelunControlsBundle: WidgetBundle {
    var body: some Widget {
        ConnectionControl()
        BluetoothOnlyControl()
        ClipboardControl()
        FindPhoneControl()
        LinkControl()
        CallControl()
        FilesControl()
        ScreenShareControl()
        WebcamControl()
    }
}
