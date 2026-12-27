import Foundation

/// Reskin: what the panel's device card and the notch overview's top band both say about a device,
/// so they use the same words, symbols and order (docs/reskin.md §4.1, §4.2).
enum DeviceBand {
    /// One status line: "Wi‑Fi · secure · 78 %" / "Bluetooth · 78 %" (PROD-57: "Bluetooth Only" when chosen) / the attention text.
    static func statusLine(_ device: DeviceState) -> String {
        let item = device.item
        guard item.isConnected else { return item.statusText }
        var parts = [item.bluetoothOnly ? (item.mode == .bluetoothOnly ? "Bluetooth Only" : "Bluetooth") : "Wi\u{2011}Fi · secure"]
        if let battery = device.battery.current {
            parts.append("\(battery.level) %\(battery.isCharging ? " · charging" : "")")
        }
        return parts.joined(separator: " · ")
    }

    /// The same line for VoiceOver, without the separators.
    static func accessibilityLabel(_ device: DeviceState) -> String {
        let item = device.item
        guard item.isConnected else { return "\(item.name), \(item.statusText)" }
        var parts = [item.name, item.bluetoothOnly ? (item.mode == .bluetoothOnly ? "Bluetooth Only" : "Bluetooth") : "Wi-Fi, secure"]
        if let battery = device.battery.current {
            parts.append("battery \(battery.level) percent\(battery.isCharging ? ", charging" : "")")
        }
        return parts.joined(separator: ", ")
    }

    /// TLS-30 (ux 2026-12-13): the collapsed notch's line while a device said it forgot this Mac (a fact, not a guess); nil: nothing to show.
    static func attentionLine(_ attention: [DeviceListItem]) -> String? {
        let forgot = attention.filter(\.forgotThisMac)
        switch forgot.count {
        case 0: return nil
        case 1: return "\(forgot[0].name) forgot this Mac"
        default: return "\(forgot.count) need attention"
        }
    }

    /// The header / band dot with its words.
    static func status(connected: Int, attention: Bool, connecting: Bool) -> (InkStatus, String) {
        if attention && connected == 0 { return (.attention, "Needs attention") }
        // ux 2026-12-13: a device that needs the user is not hidden by another one being connected.
        if attention { return (.connected, connected == 1 ? "Connected · needs attention" : "\(connected) connected · needs attention") }
        if connecting && connected == 0 { return (.connecting, "Connecting…") }
        switch connected {
        case 0: return (.notConnected, "Not connected")
        case 1: return (.connected, "Connected")
        default: return (.connected, "\(connected) connected")
        }
    }
}

extension DeviceCommand {
    /// Title, SF Symbol and the accessible name (which names the device), shared by panel and notch.
    func look(deviceName: String) -> (title: String, icon: String, help: String) {
        switch self {
        case .clipboard: ("Clipboard", "doc.on.clipboard", "Send the clipboard to \(deviceName)")
        case .sendFiles: ("Send Files…", "paperplane", "Choose files to send to \(deviceName)")
        case .ring: ("Ring", "bell", "Ring \(deviceName)")
        case .stopRing: ("Stop", "stop.circle", "Stop ringing \(deviceName)")
        case .ping: ("Ping", "wave.3.right", "Play a short alert on \(deviceName)")
        case .callFromClipboard: ("Call", "phone.arrow.up.right", "Call the phone number currently in the clipboard")
        case .linkToPhone: ("Link", "link", "Send the copied link to \(deviceName)")
        case .screenShare: ("Screen", "rectangle.on.rectangle", "Show the screen of \(deviceName)")
        case .webcam: ("Webcam", "web.camera", "Use the camera of \(deviceName) as a webcam")
        case .stopWebcam: ("Stop", "stop.circle", "Stop the webcam on \(deviceName)")
        case .phoneApp: ("Phone", "phone", "Open the Phone app of \(deviceName)")
        case .messagesApp: ("Messages", "message", "Open the messages of \(deviceName)")
        case .bluetoothOnly: ("Bluetooth Only", "dot.radiowaves.left.and.right", "Use only Bluetooth with \(deviceName)")
        }
    }
}
