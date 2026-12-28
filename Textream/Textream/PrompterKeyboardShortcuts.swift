import AppKit

/// Reading-window actions other than moving within the current page.
enum PrompterAction: Equatable {
    case togglePlayback
    case previousPage
    case nextPage
    case showPagePicker
}

/// Navigation keys are handled only by the focused reading panel.
enum PrompterKeyboardShortcuts {
    static func command(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> PromptNavigationCommand? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        if flags.isEmpty {
            switch keyCode {
            case 123: return .backSentence // Left
            case 126: return .backOneScreen // Up
            case 124: return .forwardSentence // Right
            case 125: return .forwardOneScreen // Down
            default: return nil
            }
        }
        if flags == .shift {
            switch keyCode {
            case 123: return .backWord // Shift-Left
            case 124: return .forwardWord // Shift-Right
            default: return nil
            }
        }
        if flags == .command && keyCode == 126 { return .beginning }
        return nil
    }

    static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String? = nil) -> PrompterAction? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        if flags.isEmpty && keyCode == 49 { return .togglePlayback } // Space
        guard flags == .command else { return nil }
        switch keyCode {
        case 123: return .previousPage // Command-Left
        case 124: return .nextPage // Command-Right
        default: break
        }
        if isLetter("j", keyCode: keyCode, ansiKeyCode: 38, characters: characters) { return .showPagePicker }
        return nil
    }

    /// Latin layouts report the letter itself. Other layouts (Cyrillic, Greek…)
    /// fall back to the key's ANSI position, as menu shortcuts do.
    private static func isLetter(_ letter: Character, keyCode: UInt16, ansiKeyCode: UInt16, characters: String?) -> Bool {
        guard let typed = characters?.lowercased().first else { return keyCode == ansiKeyCode }
        return typed.isASCII ? typed == letter : keyCode == ansiKeyCode
    }
}
