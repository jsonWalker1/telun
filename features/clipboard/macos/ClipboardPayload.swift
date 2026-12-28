import Foundation

/// The most a clipboard sync carries: plain text, or text and HTML together.
let maximumClipboardContentBytes = 32 * 1024

/// Whether `text` is worth sending as plain text.
func clipboardTextFits(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= maximumClipboardContentBytes
}

/// Formatted clipboard content (`clipboard.rich`, version 1): the HTML and the plain text a receiver falls back to.
struct RichClipboardContent: Codable, Equatable {
    let version: Int
    let text: String
    let html: String

    /// Nil unless both parts are present and together fit the limit.
    init?(text: String, html: String?) {
        guard let html, !text.isEmpty, !html.isEmpty, text.utf8.count + html.utf8.count <= maximumClipboardContentBytes else { return nil }
        self.version = 1
        self.text = text
        self.html = html
    }

    /// A decoded value, checked against the same rules as a new one; nil for another version.
    func validated() -> RichClipboardContent? {
        version == 1 ? RichClipboardContent(text: text, html: html) : nil
    }
}

/// The `features.update` key that says this Mac protects a sensitive clipboard (`clipboard.rich` version 2): concealed,
/// this Mac only, cleared after [SensitiveClipboard.lifetime]. A phone sends codes and passwords only to a Mac that says so.
let clipboardSensitiveCapability = "clipboard_sensitive"

/// What the source app marked private on the phone: a 2FA code or a password (`clipboard.rich` version 2).
enum SensitiveClipKind: String, Codable, Equatable {
    case code, password
}

/// `clipboard.rich` version 2: plain text the phone's source app marked sensitive, never HTML.
private struct SensitiveClipboardContent: Decodable {
    let version: Int
    let text: String
    let sensitive: SensitiveClipKind
}

/// What a received `clipboard.update` or `clipboard.rich` puts on the pasteboard.
struct IncomingClipboard: Equatable {
    let text: String
    let html: String?
    /// Set for `clipboard.rich` version 2: written concealed and cleared after a minute.
    var sensitive: SensitiveClipKind?

    /// Nil when `body` is not valid for `kind`: not UTF-8 or over the limit for plain text, not a valid version-1 or
    /// version-2 JSON for rich.
    init?(kind: String, body: Data) {
        if kind == "clipboard.rich" {
            if let content = (try? JSONDecoder().decode(RichClipboardContent.self, from: body))?.validated() {
                (text, html) = (content.text, content.html)
            } else if let content = try? JSONDecoder().decode(SensitiveClipboardContent.self, from: body),
                      content.version == 2, clipboardTextFits(content.text) {
                (text, html, sensitive) = (content.text, nil, content.sensitive)
            } else {
                return nil
            }
        } else {
            guard let plain = String(data: body, encoding: .utf8), clipboardTextFits(plain) else { return nil }
            (text, html) = (plain, nil)
        }
    }
}
