import AppIntents
import Foundation
import notify
import SwiftUI
import WidgetKit

/// PROD-57: Telun in Control Center (macOS 26+): two on/off toggles for the phone Telun.app routes to. The state comes
/// from `controls-state.json` in the app group container (written by Telun.app, ControlCenterBridge); switching a
/// toggle writes `controls-request.json` and posts a Darwin notification, the app applies it (asking first when that
/// would share again) and reloads the controls. Built with swiftc by build-app.sh, no Xcode project.
enum TelunShared {
    struct State: Codable {
        var available: Bool
        var connected: Bool
        var bluetoothOnly: Bool
        var phoneName: String?
    }

    static var container: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TelunAppGroup") as? String, !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    static func state() -> State {
        guard let url = container?.appendingPathComponent("controls-state.json"), let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else {
            return State(available: false, connected: false, bluetoothOnly: false, phoneName: nil)
        }
        return state
    }

    static func request(_ control: String, _ value: Bool) {
        guard let url = container?.appendingPathComponent("controls-request.json") else { return }
        let request: [String: Any] = ["control": control, "value": value, "at": Date().timeIntervalSince1970]
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return }
        try? data.write(to: url, options: .atomic)
        notify_post("dev.telun.mac.controls.request")
    }
}

struct ConnectionValue: ControlValueProvider {
    var previewValue: Bool { true }
    func currentValue() async throws -> Bool { TelunShared.state().connected }
}

struct BluetoothOnlyValue: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { TelunShared.state().bluetoothOnly }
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

@main
struct TelunControlsBundle: WidgetBundle {
    var body: some Widget {
        ConnectionControl()
        BluetoothOnlyControl()
    }
}
