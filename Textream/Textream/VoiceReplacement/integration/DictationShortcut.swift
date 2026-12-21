import AppKit
import Carbon.HIToolbox

/// Registers one shortcut, without monitoring other applications' keystrokes.
final class DictationShortcut {
    /// What the system holds. Its callback gets this object, which lives until it is removed,
    /// so a shortcut that is released while registered is never called.
    private final class Registration {
        weak var owner: DictationShortcut?
        var hotKey: EventHotKeyRef?
        var handler: EventHandlerRef?
        var layoutObserver: (any NSObjectProtocol)?

        func remove() {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            if let handler { RemoveEventHandler(handler) }
            if let layoutObserver { DistributedNotificationCenter.default().removeObserver(layoutObserver) }
            hotKey = nil
            handler = nil
            layoutObserver = nil
        }
    }

    private let registration = Registration()
    private var shortcut: KeyShortcut?
    private let action: () -> Void
    /// Reports a result when the keyboard layout moves the default key.
    var onLayoutChange: ((Bool) -> Void)?

    init(_ action: @escaping () -> Void) {
        self.action = action
        registration.owner = self
    }

    deinit {
        let registration = registration
        if Thread.isMainThread {
            MainActor.assumeIsolated { registration.remove() }
        } else {
            Task { @MainActor in registration.remove() }
        }
    }

    func register(_ shortcut: KeyShortcut?) -> Bool {
        unregister()
        self.shortcut = shortcut
        registration.layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shortcut == nil else { return }
                self.onLayoutChange?(self.register(nil))
            }
        }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        let status = InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x54525643, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let registration = Unmanaged<Registration>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { registration.owner?.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(registration).toOpaque(), &registration.handler)
        guard status == noErr else { return false }
        let id = EventHotKeyID(signature: 0x54525643, id: 1)
        let keys = shortcut ?? .standard
        return RegisterEventHotKey(keys.keyCode, keys.modifiers, id, target, 0, &registration.hotKey) == noErr
    }

    func unregister() { registration.remove() }
}

public extension KeyShortcut {
    /// Control–Option and the key that types D. Its position differs on Dvorak, Colemak and Turkish F.
    static var standard: KeyShortcut {
        let code = (0..<128).first { KeyboardLayout.character(for: UInt16($0)) == "d" } ?? kVK_ANSI_D
        return KeyShortcut(keyCode: UInt32(code), modifiers: UInt32(controlKey | optionKey))
    }

    /// Nil unless the key can work as a global shortcut without blocking normal typing.
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers = 0
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.command) { modifiers |= cmdKey }
        let isFunctionKey = Self.functionKeys.contains(Int(event.keyCode))
        // Option alone types characters such as @ on many layouts.
        guard modifiers & (controlKey | cmdKey) != 0 || isFunctionKey else { return nil }
        if flags.contains(.shift) { modifiers |= shiftKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(modifiers))
    }

    /// Text such as ⌃⌥D for the current keyboard layout.
    var label: String {
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { Int(modifiers) & $0.0 != 0 }.map(\.1).joined()
        let names = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
                     kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let code = Int(keyCode)
        let key = names[code] ?? Self.functionKeys.firstIndex(of: code).map { "F\($0 + 1)" }
            ?? KeyboardLayout.character(for: UInt16(truncatingIfNeeded: keyCode))?.uppercased() ?? "Key \(keyCode)"
        return symbols + key
    }

    private static var functionKeys: [Int] {
        [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
    }
}

private enum KeyboardLayout {
    static func character(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!, keyCode, UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
        }
        let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return status == noErr && !text.isEmpty ? text : nil
    }
}
