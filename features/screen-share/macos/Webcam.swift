import AppKit
import SwiftUI

/// The phone's webcam as the phone reports it in `webcam.state` (ux 2026-11-22).
struct WebcamStatus: Equatable {
    enum State: String { case waiting, on, paused, off }

    let deviceID: String
    let state: State
    let lens: String?
    let lenses: [String]
    /// Battery, heat, a call, or why it stopped; nil when all is well.
    let notice: String?

    /// Waiting for the user on the phone, on or paused: the Mac shows Stop, not Webcam.
    var isActive: Bool { state != .off }
}

/// What the webcam window's title bar shows and does.
final class WebcamControlsModel: ObservableObject {
    @Published var status: WebcamStatus?
    @Published var mirror = false
    var onLens: (String) -> Void = { _ in }
    var onPause: (Bool) -> Void = { _ in }
    var onStop: () -> Void = {}
    var onMirror: (Bool) -> Void = { _ in }
}

/// The webcam window's controls (ux 2026-11-22): the phone's notice, its lenses, Mirror preview
/// (this Mac only; what other apps would get is not mirrored), Pause and Stop.
struct WebcamControls: View {
    @ObservedObject var model: WebcamControlsModel

    var body: some View {
        let running = model.status?.state == .on || model.status?.state == .paused
        HStack(spacing: 8) {
            if let notice = model.status?.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            if let lenses = model.status?.lenses, lenses.count > 1 {
                Picker("Lens", selection: Binding(get: { model.status?.lens ?? "" }, set: { model.onLens($0) })) {
                    ForEach(lenses, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(!running)
                .help("Lens")
            }
            Toggle("Mirror", isOn: Binding(get: { model.mirror }, set: { model.mirror = $0; model.onMirror($0) }))
                .toggleStyle(.button)
                .help("Mirror the preview on this Mac")
            Button(model.status?.state == .paused ? "Resume" : "Pause") { model.onPause(model.status?.state != .paused) }
                .disabled(!running)
            Button("Stop") { model.onStop() }
                .disabled(!running)
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
    }
}

extension WebcamControls {
    /// The controls on the trailing side of the webcam window's title bar.
    static func titlebarAccessory(model: WebcamControlsModel) -> NSTitlebarAccessoryViewController {
        let controller = NSTitlebarAccessoryViewController()
        let hosting = NSHostingView(rootView: WebcamControls(model: model))
        hosting.frame.size = NSSize(width: max(hosting.fittingSize.width, 460), height: 28)
        controller.view = hosting
        controller.layoutAttribute = .trailing
        return controller
    }
}

extension WebcamStatus {
    /// Reads a `webcam.state` payload; strings are bounded, as everything from the phone is.
    init?(payload: [String: Any], deviceID: String) {
        guard payload["version"] as? Int == 1, let raw = payload["state"] as? String,
              let state = State(rawValue: raw) else { return nil }
        self.deviceID = deviceID
        self.state = state
        lens = (payload["lens"] as? String).map { String($0.prefix(12)) }
        lenses = ((payload["lenses"] as? [String]) ?? []).prefix(8).map { String($0.prefix(12)) }
        notice = (payload["notice"] as? String).map { String($0.prefix(140)) }
    }
}
