import Carbon
import Foundation

/// One system-wide keyboard shortcut (Carbon hot key): `action` runs on the main actor when it is pressed anywhere.
@MainActor
final class GlobalHotKey {
    /// "BRDG": tells our hot keys from anyone else's in the shared event stream.
    private static let signature = OSType(0x4252_4447)

    private let identifier: UInt32
    private let action: () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    /// False when the system refused the combination (another app owns it).
    private(set) var isRegistered = false

    init(keyCode: UInt32, modifiers: UInt32, identifier: UInt32 = 1, action: @escaping () -> Void) {
        self.identifier = identifier
        self.action = action
        installHandler()
        let id = EventHotKeyID(signature: Self.signature, id: identifier)
        isRegistered = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    private func installHandler() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let key = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            var which = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &which)
            guard read == noErr, which.signature == GlobalHotKey.signature, which.id == key.identifier else {
                return OSStatus(eventNotHandledErr)
            }
            Task { @MainActor in key.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
