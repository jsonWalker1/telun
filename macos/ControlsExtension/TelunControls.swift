import AppIntents
import SwiftUI
import WidgetKit

/// PROD-57: Telun in Control Center (macOS 26+). Each control only opens a telun://mode link; Telun.app applies it to
/// the routed phone (or the one that is Disconnected). Built with swiftc by build-app.sh, no Xcode project.
struct ToggleBluetoothOnlyIntent: AppIntent {
    static let title: LocalizedStringResource = "Bluetooth Only"
    static let openAppWhenRun = false
    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "telun://mode?toggle=bluetooth_only")!))
    }
}

struct ToggleConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect or Disconnect"
    static let openAppWhenRun = false
    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "telun://mode?toggle=connection")!))
    }
}

struct BluetoothOnlyControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.telun.mac.controls.bluetoothOnly") {
            ControlWidgetButton(action: ToggleBluetoothOnlyIntent()) {
                Label("Bluetooth Only", systemImage: "dot.radiowaves.left.and.right")
            }
        }
        .displayName("Telun Bluetooth Only")
        .description("Switch your phone between Bluetooth Only and Automatic.")
    }
}

struct ConnectionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.telun.mac.controls.connection") {
            ControlWidgetButton(action: ToggleConnectionIntent()) {
                Label("Telun", systemImage: "iphone.radiowaves.left.and.right")
            }
        }
        .displayName("Telun Connect")
        .description("Disconnect or connect your phone.")
    }
}

@main
struct TelunControlsBundle: WidgetBundle {
    var body: some Widget {
        BluetoothOnlyControl()
        ConnectionControl()
    }
}
