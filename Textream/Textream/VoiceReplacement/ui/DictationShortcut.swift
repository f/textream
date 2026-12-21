import Carbon.HIToolbox
import AppKit

/// Register just one shortcut, without monitoring other applications' keystrokes.
@MainActor final class DictationShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(_ action: @escaping () -> Void) { self.action = action }

    func register() -> Bool {
        if hotKey != nil { return true }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyReleased))
        let status = InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x54525643, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<DictationShortcut>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { shortcut.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        let id = EventHotKeyID(signature: 0x54525643, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey),
                                  id, target, 0, &hotKey) == noErr else {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
