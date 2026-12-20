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

/// What a received `clipboard.update` or `clipboard.rich` puts on the pasteboard.
struct IncomingClipboard: Equatable {
    let text: String
    let html: String?

    /// Nil when `body` is not valid for `kind`: not UTF-8 or over the limit for plain text, not a valid version-1 JSON for rich.
    init?(kind: String, body: Data) {
        if kind == "clipboard.rich" {
            guard let content = (try? JSONDecoder().decode(RichClipboardContent.self, from: body))?.validated() else { return nil }
            (text, html) = (content.text, content.html)
        } else {
            guard let plain = String(data: body, encoding: .utf8), clipboardTextFits(plain) else { return nil }
            (text, html) = (plain, nil)
        }
    }
}
