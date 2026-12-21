import AppKit
import Foundation

@main struct LiveDraftChecks {
    @MainActor static func main() {
        _ = NSApplication.shared
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        for initial in ["", "Before 🎙️ selected after"] {
            editor.string = initial
            let anchor = initial.isEmpty ? NSRange() : (initial as NSString).range(of: "selected")
            editor.setSelectedRange(anchor)
            var previous = ""
            for next in ["Hey", "Hey please", "Hey, please write", "Hey, please write for me", "Hey, please write for me.",
                         "Hey, please write for me.", "Merhaba 👋", "Merhaba 👋 dünya", "Merhaba", "İstanbul", "İstanbul güzel."] {
                let edit = DraftEdit(selection: anchor, previous: previous, next: next)
                let before = editor.string
                precondition(Range(edit.range, in: before) != nil)
                if !previous.isEmpty { precondition(edit.range.location >= anchor.location) }
                editor.insertText(edit.replacement, replacementRange: edit.range)
                let expected = (initial as NSString).replacingCharacters(in: anchor, with: next)
                precondition(editor.string == expected)
                precondition(editor.selectedRange() == NSRange(location: anchor.location + next.utf16.count, length: 0))
                previous = next
            }
        }
        print("NSTextView streaming insertion and replacement passed")
    }
}
