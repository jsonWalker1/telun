import Carbon
import SwiftUI

/// What a keyboard shortcut can do.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case clipboard, call, link, ping

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var defaultKey: String {
        switch self {
        case .clipboard: "C"
        case .call: "P"
        case .link, .ping: ShortcutKeys.off
        }
    }
}

/// The letters a shortcut can use and the rules for choosing them. Pure: nothing here touches the system.
enum ShortcutKeys {
    static let off = "Off"
    /// Letter → Carbon virtual key code.
    static let codes: [String: UInt32] = [
        "A": 0, "B": 11, "C": 8, "D": 2, "E": 14, "F": 3, "G": 5, "H": 4, "I": 34, "J": 38, "K": 40, "L": 37, "M": 46,
        "N": 45, "O": 31, "P": 35, "Q": 12, "R": 15, "S": 1, "T": 17, "U": 32, "V": 9, "W": 13, "X": 7, "Y": 16, "Z": 6,
    ]
    static let letters = codes.keys.sorted()

    enum Rejection: Equatable {
        case unknownKey
        case takenBy(ShortcutAction)
    }

    /// Whether `key` may be assigned to `action` given what the other actions use. "Off" is always fine.
    static func check(_ key: String, for action: ShortcutAction, assigned: [ShortcutAction: String]) -> Rejection? {
        if key == off { return nil }
        guard codes[key] != nil else { return .unknownKey }
        if let other = assigned.first(where: { $0.key != action && $0.value == key })?.key { return .takenBy(other) }
        return nil
    }

    /// Control + Option, and Shift if asked: the modifiers every shortcut needs.
    static func modifiers(shift: Bool) -> UInt32 {
        UInt32(controlKey | optionKey | (shift ? shiftKey : 0))
    }
}

/// The user's shortcut choices and the hot keys that follow from them.
@MainActor
final class ShortcutSettings: ObservableObject {
    @Published private(set) var keys: [ShortcutAction: String] = [:]
    @Published private(set) var useShift: Bool
    @Published private(set) var error: String?
    var perform: (ShortcutAction) -> Void = { _ in }

    private var hotKeys: [GlobalHotKey] = []
    private let defaults = UserDefaults.standard

    init() {
        useShift = defaults.bool(forKey: "shortcuts.shift")
        for action in ShortcutAction.allCases {
            keys[action] = defaults.string(forKey: "shortcuts.\(action.rawValue)") ?? action.defaultKey
        }
    }

    func setKey(_ key: String, for action: ShortcutAction) {
        switch ShortcutKeys.check(key, for: action, assigned: keys) {
        case .unknownKey?:
            return
        case .takenBy?:
            error = "That shortcut is already assigned to another \(ProductName.display) action"
            return
        case nil:
            break
        }
        keys[action] = key
        defaults.set(key, forKey: "shortcuts.\(action.rawValue)")
        register()
    }

    func setShift(_ value: Bool) {
        useShift = value
        defaults.set(value, forKey: "shortcuts.shift")
        register()
    }

    /// Registers a hot key for every action that has a letter; replaces the ones registered before.
    func register() {
        hotKeys.removeAll()
        error = nil
        for (index, action) in ShortcutAction.allCases.enumerated() {
            guard let code = keys[action].flatMap({ ShortcutKeys.codes[$0] }) else { continue }
            let hotKey = GlobalHotKey(keyCode: code, modifiers: ShortcutKeys.modifiers(shift: useShift),
                                      identifier: UInt32(index + 1)) { [weak self] in self?.perform(action) }
            if !hotKey.isRegistered { error = "A shortcut is in use by another app. Choose a different key or add Shift." }
            hotKeys.append(hotKey)
        }
    }
}

struct ShortcutSettingsView: View {
    @ObservedObject var shortcuts: ShortcutSettings

    var body: some View {
        Section("Keyboard shortcuts") {
            Text("Shortcuts use Control + Option and the selected key.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(isOn: Binding(get: { shortcuts.useShift }, set: shortcuts.setShift)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Also require Shift")
                    Text("Control + Option + Shift and the key, for when another app already uses Control + Option.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            ForEach(ShortcutAction.allCases) { action in
                Picker(action.title, selection: Binding(get: { shortcuts.keys[action] ?? ShortcutKeys.off },
                                                        set: { shortcuts.setKey($0, for: action) })) {
                    Text(ShortcutKeys.off).tag(ShortcutKeys.off)
                    ForEach(ShortcutKeys.letters, id: \.self) { Text($0).tag($0) }
                }
            }
            if let error = shortcuts.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }
}
