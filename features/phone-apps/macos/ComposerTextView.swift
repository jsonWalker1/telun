import AppKit
import SwiftUI

/// The Messages composer (user 2026-11-25: no spell check in texts). An NSTextView, as in Apple's
/// Messages: spelling and grammar are checked as you type, in the system's languages ("Automatic by
/// Language") or the one chosen in its right-click menu ▸ Spelling Language (kept for next time).
/// Return sends, Option-Return adds a line; it grows to six lines, then scrolls.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    /// Set to true to put the cursor here; it goes back to false once done.
    @Binding var focus: Bool
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ComposerScrollView {
        SpellingLanguage.applySaved()
        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.isContinuousSpellCheckingEnabled = true
        textView.isGrammarCheckingEnabled = true
        // Autocorrect, replacements and smart quotes as the user set them in System Settings ▸ Keyboard.
        textView.isAutomaticSpellingCorrectionEnabled = NSSpellChecker.isAutomaticSpellingCorrectionEnabled
        textView.isAutomaticTextReplacementEnabled = NSSpellChecker.isAutomaticTextReplacementEnabled
        textView.isAutomaticQuoteSubstitutionEnabled = NSSpellChecker.isAutomaticQuoteSubstitutionEnabled
        textView.isAutomaticDashSubstitutionEnabled = NSSpellChecker.isAutomaticDashSubstitutionEnabled
        textView.placeholder = placeholder
        textView.string = text
        textView.setAccessibilityPlaceholderValue(placeholder)

        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: ComposerScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.textView else { return }
        if textView.string != text {
            textView.string = text
            scroll.invalidateIntrinsicContentSize()
        }
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
            textView.setAccessibilityPlaceholderValue(placeholder)
        }
        if focus {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
                focus = false
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView

        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            textView.enclosingScrollView?.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Option-Return arrives as insertNewlineIgnoringFieldEditor and adds a line as usual.
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onSubmit()
            return true
        }
    }
}

/// Sizes to its text: one line up to six, then it scrolls.
final class ComposerScrollView: NSScrollView {
    static let maxLines: CGFloat = 6

    var textView: ComposerNSTextView? { documentView as? ComposerNSTextView }

    override var intrinsicContentSize: NSSize {
        guard let textView, let manager = textView.layoutManager, let container = textView.textContainer else {
            return super.intrinsicContentSize
        }
        manager.ensureLayout(for: container)
        let line = manager.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: NSFont.systemFontSize))
        let used = manager.usedRect(for: container).height
        return NSSize(width: NSView.noIntrinsicMetric, height: min(max(used, line), line * Self.maxLines).rounded(.up))
    }

    override func layout() {
        super.layout()
        // A new width rewraps the text: the height may change with it.
        if let textView, textView.frame.width != contentSize.width {
            textView.frame.size.width = contentSize.width
            invalidateIntrinsicContentSize()
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var placeholder = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        (placeholder as NSString).draw(at: textContainerOrigin, withAttributes: [
            .font: font ?? .systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.placeholderTextColor,
        ])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    /// Telun runs without a visible menu bar: the usual editing shortcuts work here all the same.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "x": cut(nil)
        case "c": copy(nil)
        case "v": paste(nil)
        case "a": selectAll(nil)
        case "z": undoManager?.undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// The standard menu (Spelling and Grammar, Substitutions…) plus the dictionary's language.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        let item = NSMenuItem(title: "Spelling Language", action: nil, keyEquivalent: "")
        item.submenu = SpellingLanguage.menu()
        menu.addItem(item)
        return menu
    }
}

/// The spelling and grammar language for Telun's text fields: automatic (the system's languages,
/// as macOS does by default) or one dictionary. Kept in Telun's own settings.
@MainActor
enum SpellingLanguage {
    private static let key = "settings.messages.spellingLanguage"
    private static var applied = false

    static func applySaved() {
        guard !applied else { return }
        applied = true
        apply(UserDefaults.standard.string(forKey: key))
    }

    /// nil: automatic by language.
    static func apply(_ code: String?) {
        let checker = NSSpellChecker.shared
        if let code, checker.availableLanguages.contains(code), checker.setLanguage(code) {
            checker.automaticallyIdentifiesLanguages = false
            UserDefaults.standard.set(code, forKey: key)
        } else {
            checker.automaticallyIdentifiesLanguages = true
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func menu() -> NSMenu {
        let menu = NSMenu()
        let checker = NSSpellChecker.shared
        let automatic = checker.automaticallyIdentifiesLanguages
        menu.addItem(entry("Automatic by Language", code: nil, on: automatic))
        menu.addItem(.separator())
        let languages = checker.availableLanguages.map { (code: $0, name: Locale.current.localizedString(forIdentifier: $0) ?? $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for language in languages {
            menu.addItem(entry(language.name, code: language.code, on: !automatic && checker.language() == language.code))
        }
        return menu
    }

    private static func entry(_ title: String, code: String?, on: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(Target.choose(_:)), keyEquivalent: "")
        item.target = Target.shared
        item.representedObject = code
        item.state = on ? .on : .off
        return item
    }

    private final class Target: NSObject {
        static let shared = Target()
        @objc func choose(_ sender: NSMenuItem) {
            let code = sender.representedObject as? String
            MainActor.assumeIsolated { SpellingLanguage.apply(code) }
        }
    }
}
