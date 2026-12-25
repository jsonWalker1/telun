import AppKit

/// The app's single NSServices provider (`NSApplication.servicesProvider`): each service declared in
/// Info.plist is forwarded to the feature that owns it.
@MainActor
final class TelunServices: NSObject {
    private let call: CallServiceProvider
    private let files: FileSendServiceProvider
    private let text: TextSendServiceProvider

    init(call: CallServiceProvider, files: FileSendServiceProvider, text: TextSendServiceProvider) {
        self.call = call
        self.files = files
        self.text = text
    }

    /// "Send Text with Telun": the selected text to a phone (clipboard feature).
    @objc func sendTextWithTelun(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        text.sendTextWithTelun(pasteboard, userData: userData, error: error)
    }

    /// "Call with Telun" (calls feature).
    @objc func callWithTelun(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        call.callWithTelun(pasteboard, userData: userData, error: error)
    }

    /// "Send to Telun…" from Finder (files feature, MD-6).
    @objc func sendToTelun(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        files.sendToTelun(pasteboard, userData: userData, error: error)
    }
}
