import AppKit
import ApplicationServices

protocol SelectionAccess {
    func capture() throws -> any DictationDraft
}

protocol DictationDraft {
    var canRevise: Bool { get }
    func update(_ text: String) async throws
}

enum DictationTargetError: Error {
    case missingAccess, unsupported, secure, changed, rejected
}

private extension AXUIElement {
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
              AXUIElementSetAttributeValue(self, kAXSelectedTextRangeAttribute as CFString, value) == .success else {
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
    func capture() throws -> any DictationDraft {
        guard AXIsProcessTrusted() else { throw DictationTargetError.missingAccess }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            throw DictationTargetError.unsupported
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.35)
        if root.attribute(kAXFocusedUIElementAttribute) == nil {
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let focus = root.attribute(kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { throw DictationTargetError.unsupported }
        let element = focus as! AXUIElement
        guard element.attribute(kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {
            throw DictationTargetError.secure
        }
        let role = element.attribute(kAXRoleAttribute) as? String ?? ""
        let range = element.selectionRange
        let editable = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            || element.attribute("AXEditable") as? Bool == true
        guard editable || range != nil || element.attribute(kAXSelectedTextAttribute) as? String != nil else {
            throw DictationTargetError.unsupported
        }
        return EditorDraft(app: app, root: root, element: element, range: range)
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

    private func validateFocus() throws {
        try Task.checkCancellation()
        guard !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let focus = root.attribute(kAXFocusedUIElementAttribute), CFEqual(focus, element),
              element.attribute(kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {
            throw DictationTargetError.changed
        }
        if let window {
            guard let now = root.attribute(kAXFocusedWindowAttribute), CFEqual(now, window) else {
                throw DictationTargetError.changed
            }
        }
    }

    func update(_ rawText: String) async throws {
        let text = usesDirectNewlines ? rawText : rawText.replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty, text != written else { return }
        try validateFocus()
        let previous = element.attribute(kAXValueAttribute) as? String
        guard element.selectionRange == expectedRange, previous == expectedValue else {
            throw DictationTargetError.changed
        }
        let edit = DraftEdit(selection: anchor ?? NSRange(), previous: written, next: text)
        if !written.isEmpty && edit.range.length > 0 {
            // Never backspace blindly. Reselect only text we can still identify.
            guard let anchor, let previous,
                  let owned = Range(NSRange(location: anchor.location, length: written.utf16.count), in: previous),
                  previous[owned] == written, await element.select(edit.range) else {
                throw DictationTargetError.changed
            }
        }
        try validateFocus()
        var direct = false
        if (!preferTyping || edit.replacement.isEmpty), anchor != nil, canSetText {
            direct = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, edit.replacement as CFString) == .success
        }
        if direct {
            try await Task.sleep(for: .milliseconds(30))
            try validateFocus()
        }
        var effectiveText = text
        // Some native wrappers return success without touching the field.
        if !direct || (previous != nil && previous == element.attribute(kAXValueAttribute) as? String
                       && element.selectionRange == edit.range && previous != text) {
            guard !edit.replacement.isEmpty else { throw DictationTargetError.rejected }
            try await typeText(edit.replacement, replacing: edit.range.length)
            if usesDirectNewlines {
                usesDirectNewlines = false
                let typed = edit.replacement.replacingOccurrences(of: "\n", with: " ")
                let prefixLen = text.utf16.count - edit.replacement.utf16.count
                effectiveText = (text as NSString).substring(to: prefixLen) + typed
            }
        }
        try validateFocus()
        let value = element.attribute(kAXValueAttribute) as? String
        let caret = element.selectionRange
        if let anchor {
            let end = anchor.location + effectiveText.utf16.count
            if let caret, caret != NSRange(location: end, length: 0) {
                guard let value, let owned = Range(NSRange(location: anchor.location, length: effectiveText.utf16.count), in: value),
                      value[owned] == effectiveText, caret.location == anchor.location, caret.length == effectiveText.utf16.count,
                      await element.select(NSRange(location: end, length: 0)) else { throw DictationTargetError.rejected }
            }
        } else if previous != nil && previous == value {
            throw DictationTargetError.rejected
        }
        expectedRange = element.selectionRange
        expectedValue = value
        written = effectiveText
    }

    // Unicode key events let chat and web editors receive ordinary text
    // input without invoking a menu command or generating a Return key.
    private func typeText(_ text: String, replacing length: Int) async throws {
        for character in text {
            try validateFocus()
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                throw DictationTargetError.rejected
            }
            let units = Array((character.isNewline ? " " : String(character)).utf16)
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.postToPid(app.processIdentifier)
            }
        }
        // Wait for the destination to consume the entire revision before
        // checking the cursor or processing a newer recognition result.
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(25))
            try validateFocus()
            if let before = expectedValue, let after = element.attribute(kAXValueAttribute) as? String,
               before != after, after.utf16.count >= before.utf16.count - length + text.utf16.count {
                break
            }
        }
    }
}
