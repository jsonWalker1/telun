import Foundation

/// REL-29 (owner 2026-12-20): KVM (pointer, gestures and keys to the phone) and screen share (the phone's screen in a window,
/// Remote Start) are not part of the official release. They stay in the code and in debug (test) builds; a release build
/// (`swift build -c release`, macos/package-release.sh) does not offer them and does not answer their messages.
/// `labs` is the one switch: SwiftPM defines DEBUG for debug builds and for no other.
enum LabsBuild {
    static let enabled: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    /// Whether the build offers [feature] at all; a Labs-only feature is never on, never advertised, never answered in release.
    static func offers(_ feature: TelunFeature, labs: Bool = enabled) -> Bool { labs || feature != .remoteScreenShare }

    /// The message kinds of the input (KVM) channel; a release build ignores them (the video kinds stay: the webcam uses that channel).
    static func isInputKind(_ kind: String) -> Bool { kind.hasPrefix("input.") }
}
