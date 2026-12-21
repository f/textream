import AppKit
import ApplicationServices

protocol SelectionAccess {
    func capture() async throws -> any DictationDraft
}

protocol DictationDraft {
    var canRevise: Bool { get }
    func update(_ text: String) async throws
}

enum DictationTargetError: Error {
    case missingAccess, unsupported, secure, changed, rejected

    var message: String {
        switch self {
        case .missingAccess: "Enable Accessibility in System Settings."
        case .unsupported: "Click an editable field first, then start again."
        case .secure: "Password fields are excluded."
        case .changed: "Focus or text changed · dictation stopped"
        case .rejected: "Editor rejected typing · check the cursor"
        }
    }
}

private extension AXUIElement {
    /// Whether the app was too busy to answer. That says nothing about its focus.
    func isBusy(_ name: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, name as CFString, &value) == .cannotComplete
    }

    var isSecure: Bool { attribute(kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole }

    var isEditable: Bool {
        let role = attribute(kAXRoleAttribute) as? String ?? ""
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            || attribute("AXEditable") as? Bool == true
            || selectionRange != nil || attribute(kAXSelectedTextAttribute) as? String != nil
    }

    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value
    }

    var selectionRange: NSRange? {
        guard let value = attribute(kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var raw = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &raw),
              raw.location >= 0, raw.length >= 0, raw.location < Int.max - raw.length else { return nil }
        return NSRange(location: raw.location, length: raw.length)
    }

    func select(_ range: NSRange) async -> Bool {
        var raw = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &raw),
              // A busy app can apply the selection after the call times out.
              [.success, .cannotComplete].contains(AXUIElementSetAttributeValue(self, kAXSelectedTextRangeAttribute as CFString, value)) else {
            return false
        }
        if selectionRange == range { return true }
        // Multi-process browsers and Electron apps update AX selection asynchronously.
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(12))
            if selectionRange == range { return true }
        }
        return false
    }
}

struct ActiveSelection: SelectionAccess {
    func capture() async throws -> any DictationDraft {
        guard AXIsProcessTrusted() else { throw DictationTargetError.missingAccess }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            throw DictationTargetError.unsupported
        }
        // A timeout on one element does not cover its children. The system-wide element sets
        // it for the process, so a frozen app cannot block this one for several seconds.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if let element = Self.editor(in: root) { return try draft(app, root, element) }
        // Electron builds its accessibility tree after a delay once a client asks for it.
        guard AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success else {
            throw DictationTargetError.unsupported
        }
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(100))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { break }
            if let element = Self.editor(in: root) { return try draft(app, root, element) }
        }
        throw DictationTargetError.unsupported
    }

    private static func editor(in root: AXUIElement) -> AXUIElement? {
        guard let focus = root.attribute(kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        let element = focus as! AXUIElement
        return element.isSecure || element.isEditable ? element : nil
    }

    private func draft(_ app: NSRunningApplication, _ root: AXUIElement, _ element: AXUIElement) throws -> any DictationDraft {
        guard !element.isSecure else { throw DictationTargetError.secure }
        return EditorDraft(app: app, root: root, element: element, range: element.selectionRange)
    }
}

private final class EditorDraft: DictationDraft {
    let app: NSRunningApplication
    let root: AXUIElement
    let element: AXUIElement
    let window: CFTypeRef?
    let anchor: NSRange?
    let preferTyping: Bool
    let canSetText: Bool
    let canRevise: Bool
    var usesDirectNewlines: Bool
    var ignoresDirectText = false
    var expectedRange: NSRange?
    var expectedValue: String?
    var written = ""

    init(app: NSRunningApplication, root: AXUIElement, element: AXUIElement, range: NSRange?) {
        self.app = app
        self.root = root
        self.element = element
        window = root.attribute(kAXFocusedWindowAttribute)
        anchor = range
        expectedRange = range
        let initialValue = element.attribute(kAXValueAttribute) as? String
        expectedValue = initialValue
        let bundle = app.bundleIdentifier?.lowercased() ?? ""
        preferTyping = ["whatsapp", "safari", "chrome", "firefox", "thebrowser", "edgemac", "brave", "electron"]
            .contains { bundle.contains($0) }
        var rangeSettable = DarwinBoolean(false)
        let canSetRange = AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &rangeSettable) == .success
            && rangeSettable.boolValue
        var textSettable = DarwinBoolean(false)
        canSetText = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &textSettable) == .success
            && textSettable.boolValue
        canRevise = range != nil && initialValue != nil && canSetRange
        usesDirectNewlines = !preferTyping && range != nil && canSetText
    }

    private func validateFocus() async throws {
        for _ in 0..<3 {
            try Task.checkCancellation()
            if hasFocus { return }
            guard root.isBusy(kAXFocusedUIElementAttribute) else { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        // The app may have answered between the two reads.
        guard hasFocus else { throw DictationTargetError.changed }
    }

    private var hasFocus: Bool {
        guard !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let focus = root.attribute(kAXFocusedUIElementAttribute), CFEqual(focus, element), !element.isSecure else { return false }
        guard let window else { return true }
        return root.attribute(kAXFocusedWindowAttribute).map { CFEqual($0, window) } ?? false
    }

    func update(_ rawText: String) async throws {
        let text = usesDirectNewlines ? rawText : rawText.replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty, text != written else { return }
        try await validateFocus()
        let before = try await contents()
        let previous = before.value
        guard before.range == expectedRange, previous == expectedValue else {
            throw DictationTargetError.changed
        }
        var edit = DraftEdit(selection: anchor ?? NSRange(), previous: written, next: text)
        let writesDirectly = canSetText && !ignoresDirectText && anchor != nil
        if !writesDirectly { edit = edit.retypingLastCharacter(of: text) }
        if !written.isEmpty && edit.range.length > 0 { try await selectOwned(edit.range, in: previous) }
        try await validateFocus()
        var direct = false
        if (!preferTyping || edit.replacement.isEmpty), writesDirectly {
            let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, edit.replacement as CFString)
            if status == .success || status == .cannotComplete {
                // Some native wrappers return success without touching the field, and others
                // apply the text late. Typing too early would insert it twice.
                let range = edit.range
                direct = try await settles(within: status == .success ? .milliseconds(400) : .seconds(3)) {
                    $0.value != previous || $0.range != range
                }
                // The text can still arrive, so typing it now is not safe.
                if !direct, status == .cannotComplete { throw DictationTargetError.rejected }
                // Without a readable value there is no sign that the write was ignored.
                if !direct, previous == nil || previous == text { direct = true }
                ignoresDirectText = !direct
            }
        }
        var effectiveText = text
        if !direct {
            if edit.replacement.isEmpty {
                edit = edit.retypingLastCharacter(of: text)
                guard !edit.replacement.isEmpty else { throw DictationTargetError.rejected }
                try await selectOwned(edit.range, in: previous)
            }
            let typed = edit.replacement.replacingOccurrences(of: "\n", with: " ")
            effectiveText = (text as NSString).substring(to: text.utf16.count - edit.replacement.utf16.count) + typed
            usesDirectNewlines = false
            try await typeText(typed, replacing: edit.range.length, caret: anchor.map { $0.location + effectiveText.utf16.count })
        }
        try await validateFocus()
        let after = try await contents()
        let value = after.value
        let caret = after.range
        var finalRange = caret
        if let anchor {
            let end = anchor.location + effectiveText.utf16.count
            if let caret, caret != NSRange(location: end, length: 0) {
                guard let value, let owned = Range(NSRange(location: anchor.location, length: effectiveText.utf16.count), in: value),
                      value[owned] == effectiveText, caret.location == anchor.location, caret.length == effectiveText.utf16.count,
                      await element.select(NSRange(location: end, length: 0)) else { throw DictationTargetError.rejected }
                finalRange = NSRange(location: end, length: 0)
            }
        } else if previous != nil && previous == value {
            throw DictationTargetError.rejected
        }
        expectedRange = finalRange
        expectedValue = value
        written = effectiveText
    }

    /// Never backspace blindly. Reselect only text we can still identify.
    private func selectOwned(_ range: NSRange, in value: String?) async throws {
        guard let anchor, let value,
              let owned = Range(NSRange(location: anchor.location, length: written.utf16.count), in: value),
              value[owned] == written, await element.select(range) else {
            throw DictationTargetError.changed
        }
    }

    // Unicode key events let chat and web editors receive ordinary text
    // input without invoking a menu command or generating a Return key.
    private func typeText(_ text: String, replacing length: Int, caret: Int?) async throws {
        for character in text {
            try await validateFocus()
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                throw DictationTargetError.rejected
            }
            let units = Array(String(character).utf16)
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.postToPid(app.processIdentifier)
            }
        }
        // Wait for the destination to consume the entire revision before checking the cursor
        // or processing a newer result. Heavy web editors need longer for long phrases.
        let before = expectedValue
        _ = try await settles(within: .milliseconds(min(5000, 400 + 10 * text.count))) {
            if let caret, let range = $0.range { return range == NSRange(location: caret, length: 0) }
            guard let before, let after = $0.value else { return false }
            return before != after && after.utf16.count >= before.utf16.count - length + text.utf16.count
        }
    }

    private typealias Contents = (value: String?, range: NSRange?)

    /// Nil while the app is too busy to answer.
    private var currentContents: Contents? {
        let value = element.attribute(kAXValueAttribute) as? String
        let range = element.selectionRange
        if value == nil, element.isBusy(kAXValueAttribute) { return nil }
        if range == nil, element.isBusy(kAXSelectedTextRangeAttribute) { return nil }
        return (value, range)
    }

    private func contents() async throws -> Contents {
        for _ in 0..<5 {
            if let contents = currentContents, contents.value != nil || expectedValue == nil,
               contents.range != nil || expectedRange == nil { return contents }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw DictationTargetError.changed
    }

    private func settles(within limit: Duration, _ condition: (Contents) -> Bool) async throws -> Bool {
        let start = ContinuousClock.now
        repeat {
            try await Task.sleep(for: .milliseconds(25))
            try await validateFocus()
            if let contents = currentContents, condition(contents) { return true }
        } while start.duration(to: .now) < limit
        return false
    }
}
